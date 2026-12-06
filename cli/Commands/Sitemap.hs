{-# LANGUAGE OverloadedStrings #-}
module Commands.Sitemap
    ( generateContentSitemap
    , hasContentFeature
    , parseDomain
    , parsePathTable
    , parseContentBanks
    , bankPathFnName
    ) where

import Data.List (nubBy)
import Data.Maybe (mapMaybe, fromMaybe)
import Data.Time (defaultTimeLocale, formatTime)
import qualified Data.Text as T
import qualified Data.Text.IO as TIO
import System.Directory (createDirectoryIfMissing, doesFileExist)
import System.FilePath ((</>))

import Lurk.Content
import Lurk.Sitemap
import qualified Log

-- | True when Main.hs uses the content feature (plan markers).
hasContentFeature :: T.Text -> Bool
hasContentFeature content =
    any (`T.isInfixOf` content)
        [ "initContent"
        , "Lurk.Content"
        , "loadContent"
        ]

-- | Generate the content sitemap under @public/@.
-- Default file: @public/sitemap-content.xml@; override base name with the argument.
-- Returns 'Left' after logging the error.
generateContentSitemap :: Maybe String -> IO (Either String ())
generateContentSitemap mName = do
    mainExists <- doesFileExist "Main.hs"
    if not mainExists
        then failWith "Main.hs not found (run from the project root)"
        else do
            mainContent <- TIO.readFile "Main.hs"
            if not (hasContentFeature mainContent)
                then failWith "content feature not detected in Main.hs (initContent / Lurk.Content / loadContent)"
                else do
                    pathsOk <- doesFileExist "Paths.hs"
                    contentOk <- doesFileExist "Content.hs"
                    if not pathsOk || not contentOk
                        then failWith "Paths.hs and Content.hs are required"
                        else do
                            pathsSrc <- TIO.readFile "Paths.hs"
                            contentSrc <- TIO.readFile "Content.hs"
                            case parseDomain pathsSrc of
                                Nothing -> failWith "domain = \"...\" not found in Paths.hs"
                                Just domain -> case parseContentBanks contentSrc of
                                    [] -> failWith "contentBank equations not found in Content.hs"
                                    banks -> do
                                        let pathTable = parsePathTable pathsSrc
                                        store <- loadContent contentRoot
                                        let (urls, warns) =
                                                buildSitemapUrls domain pathTable banks (storeDocs store)
                                        mapM_ (Log.logInfo . T.unpack) warns
                                        if null urls
                                            then failWith "no URLs built — check contentBank ↔ *Path mapping in Paths.hs"
                                            else writeOut mName urls

writeOut :: Maybe String -> [SitemapUrl] -> IO (Either String ())
writeOut mName urls = do
    let name = fromMaybe "sitemap-content" mName
        fileName
            | ".xml" `T.isSuffixOf` T.pack name = T.pack name
            | otherwise = T.pack name <> ".xml"
        outDir = "public"
        outPath = outDir </> T.unpack fileName
        xml = renderSitemap urls
    createDirectoryIfMissing True outDir
    TIO.writeFile outPath xml
    Log.logSuccess $ "Wrote " <> outPath <> " (" <> show (length urls) <> " URLs)"
    pure (Right ())

failWith :: String -> IO (Either String ())
failWith msg = Log.logError msg >> pure (Left msg)

-- | @articles/en/@ → @articlesPath@
bankPathFnName :: T.Text -> T.Text
bankPathFnName bank =
    let seg = T.takeWhile (/= '/') (T.dropWhile (== '/') bank)
    in if T.null seg then "" else seg <> "Path"

-- | @domain = "https://…"@ in Paths.hs
parseDomain :: T.Text -> Maybe T.Text
parseDomain src = case mapMaybe go (T.lines src) of
    (x:_) -> Just x
    []    -> Nothing
  where
    go line
        | "--" `T.isPrefixOf` T.strip line = Nothing
        | otherwise = case T.words (T.strip line) of
            ["domain", "=", quoted] -> unquoteLiteral quoted
            _ -> Nothing

-- | Simple @fn LANG = "/path/"@ equations (absolute paths only).
parsePathTable :: T.Text -> [(T.Text, T.Text, T.Text)]
parsePathTable src = mapMaybe go (T.lines src)
  where
    go line
        | "--" `T.isPrefixOf` T.strip line = Nothing
        | otherwise = case T.words (T.strip line) of
            [fn, lang, "=", quoted]
                | Just p <- unquoteLiteral quoted
                , "/" `T.isPrefixOf` p
                -> Just (fn, lang, p)
            _ -> Nothing

-- | @contentBank LANG = "bank/prefix/"@ equations.
parseContentBanks :: T.Text -> [(T.Text, T.Text)]
parseContentBanks src = mapMaybe go (T.lines src)
  where
    go line
        | "--" `T.isPrefixOf` T.strip line = Nothing
        | otherwise = case T.words (T.strip line) of
            [fn, lang, "=", quoted]
                | fn == "contentBank"
                , Just p <- unquoteLiteral quoted
                -> Just (lang, p)
            _ -> Nothing

unquoteLiteral :: T.Text -> Maybe T.Text
unquoteLiteral t =
    let s = T.strip t
    in if T.isPrefixOf "\"" s && T.isSuffixOf "\"" s && T.length s >= 2
        then Just (T.init (T.tail s))
        else Nothing

-- | Build sitemap entries: URL from Paths path fn + doc id; lastmod from doc date.
-- Warnings for banks with no matching @*Path@ equation (bank path is never used as URL).
buildSitemapUrls
    :: T.Text                          -- ^ domain
    -> [(T.Text, T.Text, T.Text)]      -- ^ path table (fn, lang, path)
    -> [(T.Text, T.Text)]              -- ^ contentBanks (lang, bank)
    -> [MarkdownDoc]
    -> ([SitemapUrl], [T.Text])
buildSitemapUrls domain pathTable banks docs =
    let (urls, warns) = foldl step ([], []) banks
    in (nubBy sameLoc urls, reverse warns)
  where
    sameLoc a b = suLoc a == suLoc b

    step (urls, warns) (lang, bank) =
        let fn = bankPathFnName bank
            mPath = lookup (fn, lang) [((f, l), p) | (f, l, p) <- pathTable]
        in case mPath of
            Nothing ->
                ( urls
                , ("no Paths.hs equation for " <> fn <> " " <> lang <> " — bank skipped") : warns
                )
            Just path ->
                let new =
                        [ SitemapUrl
                            { suLoc = normDomain domain <> path <> docId md <> "/"
                            , suLastMod = Just (T.pack (formatTime defaultTimeLocale "%Y-%m-%d" (docDate md)))
                            }
                        | md <- docsInBank bank docs
                        ]
                in (reverse new ++ urls, warns)

    normDomain = T.dropWhileEnd (== '/')
