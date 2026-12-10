-- | Markdown content: scan @content/@ into memory, look up by id.
--
-- Project defines its own records and only derives 'ContentItem'
-- (mapping lives via 'GFromMarkdown'):
--
-- @
-- -- Content.hs (project root)
-- {-\# LANGUAGE DeriveAnyClass, DeriveGeneric \#-}
-- data Article = Article { id :: Text, title :: Text, body :: Html, ... }
--     deriving (Generic, ContentItem)
--
-- -- Controller
-- articleAction = do
--     i <- pathParam "id"
--     article <- getContent i
--     render $ articleView article
--
-- articlesAction = do
--     arts <- getContentSub (contentBank ?lang)   -- bank :: Text
--     render $ articleListView arts
-- @
module Lurk.Content
    ( -- * Document
      MarkdownDoc(..)
    , docId
    , docLang
    , docTitle
    , docDate
    , docFrontmatter
    , docBody
    , docPath
    , dateToText
      -- * Item conversion
    , ContentItem(..)
    , GFromMarkdown
    , FromField
      -- * Store
    , ContentStore
    , contentRoot
    , initContent
    , loadContent
    , getStore
      -- * Action helpers
    , getContent
    , getContentSub
    , getContentAll
      -- * Pure queries
    , findDocById
    , docsInBank
    , allDocs
    , storeDocs
      -- * Parsing
    , parseFrontmatter
    , parseMarkdownDoc
    , parseDateYMD
    ) where

import Control.Applicative ((<|>))
import Control.Monad.IO.Class (liftIO)
import Data.Char (toLower)
import Data.Functor.Identity (runIdentity)
import Data.IORef (IORef, newIORef, readIORef, writeIORef)
import Data.List (find, isPrefixOf, isSuffixOf, sortOn)
import Data.Map (Map)
import Data.Map qualified as Map
import Data.Maybe (fromMaybe, mapMaybe)
import Data.Ord (Down(..))
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Lazy qualified as TL
import Data.Time (UTCTime, defaultTimeLocale, formatTime, parseTimeM)
{-# LANGUAGE ExplicitNamespaces #-}
import GHC.Generics
    ( Generic(..)
    , K1(..)
    , M1(..)
    , U1(..)
    , V1
    , (:*:)(..)
    , (:+:)(..)
    , D1
    , C1
    , S1
    , Selector(selName)
    , to
    , Rep
    )
import Network.HTTP.Types (status404)
import System.Directory (doesDirectoryExist, getModificationTime, listDirectory)
import System.FilePath (dropExtension, makeRelative, normalise, (</>))
import System.IO (hPutStrLn, stderr)
import System.IO.Unsafe (unsafePerformIO)
import Web.Scotty (finish, html, status)

import Commonmark (commonmarkWith, defaultSyntaxSpec)
import Commonmark qualified as CM
import Commonmark.Html qualified as CMH
import Commonmark.Extensions (pipeTableSpec)

import Lurk.Core (Action)
import Lurk.Error (error404View)
import Lurk.Html (Html(..), escapeHtml)
import Lurk.Html qualified as LH

-- | One markdown file under @content/@, already rendered.
data MarkdownDoc = MarkdownDoc
    { mdPath        :: FilePath        -- ^ Path relative to the content root
    , mdFrontmatter :: Map Text Text   -- ^ Open key\/value map — no fixed schema
    , mdBody        :: Html            -- ^ Rendered markdown body
    , mdMtime       :: UTCTime         -- ^ File modification time
    }

-- | Convert a parsed document into an application type.
-- Return 'Nothing' to treat the document as missing (404).
--
-- With @DeriveGeneric@ + @DeriveAnyClass@ (or an empty @instance ContentItem T@),
-- field names are looked up as frontmatter keys. Special keys:
-- @id@ → 'docId', @title@ → 'docTitle', @date@ → 'docDate', @body@ → 'docBody'.
class ContentItem a where
    fromMarkdown :: MarkdownDoc -> Maybe a
    default fromMarkdown
        :: (Generic a, GFromMarkdown (Rep a))
        => MarkdownDoc -> Maybe a
    fromMarkdown md = to <$> gFromMarkdown md

-- | Generic field-by-field decode used by the 'ContentItem' default.
-- Exported so empty instances in other modules can solve the default's constraints.
class GFromMarkdown f where
    gFromMarkdown :: MarkdownDoc -> Maybe (f p)

-- | Decode one record field from a document (key = selector name).
class FromField a where
    fromField :: Text -> MarkdownDoc -> Maybe a

instance FromField Text where
    fromField key md = case key of
        "id"    -> Just (docId md)
        "title" -> Just (docTitle md)
        _       -> Map.lookup key (mdFrontmatter md)

instance FromField (Maybe Text) where
    fromField key md = Just $ case key of
        "lang" -> docLang md
        _      -> Map.lookup key (mdFrontmatter md)

instance FromField UTCTime where
    fromField key md = case key of
        "date" -> Just (docDate md)
        _      -> Map.lookup key (mdFrontmatter md) >>= parseDateYMD

instance FromField Html where
    fromField key md = case key of
        "body" -> Just (docBody md)
        _      -> escapeHtml <$> Map.lookup key (mdFrontmatter md)

instance GFromMarkdown V1 where
    gFromMarkdown _ = Nothing

instance GFromMarkdown U1 where
    gFromMarkdown _ = Just U1

instance (GFromMarkdown f, GFromMarkdown g) => GFromMarkdown (f :*: g) where
    gFromMarkdown md = (:*:) <$> gFromMarkdown md <*> gFromMarkdown md

instance (GFromMarkdown f, GFromMarkdown g) => GFromMarkdown (f :+: g) where
    gFromMarkdown md =
        (L1 <$> gFromMarkdown md) <|> (R1 <$> gFromMarkdown md)

instance GFromMarkdown f => GFromMarkdown (D1 c f) where
    gFromMarkdown md = M1 <$> gFromMarkdown md

instance GFromMarkdown f => GFromMarkdown (C1 c f) where
    gFromMarkdown md = M1 <$> gFromMarkdown md

instance (Selector s, FromField a) => GFromMarkdown (S1 s (K1 i a)) where
    gFromMarkdown md =
        let key = T.pack $ selName (undefined :: S1 s (K1 i a) ())
        in M1 . K1 <$> fromField key md

-- | In-memory scan of the content tree.
newtype ContentStore = ContentStore [MarkdownDoc]

-- | Hardcoded content root.
contentRoot :: FilePath
contentRoot = "content"

{-# NOINLINE contentStoreRef #-}
contentStoreRef :: IORef (Maybe ContentStore)
contentStoreRef = unsafePerformIO (newIORef Nothing)

-- | Scan @content/@ and install the store.
initContent :: IO ()
initContent = do
    store <- loadContent contentRoot
    writeIORef contentStoreRef (Just store)

-- | Load a content tree from an explicit root into a 'ContentStore'.
loadContent :: FilePath -> IO ContentStore
loadContent root = do
    exists <- doesDirectoryExist root
    if not exists
        then pure (ContentStore [])
        else do
            files <- listMarkdownFiles root
            docs <- mapM (loadDoc root) files
            pure (ContentStore docs)

-- | Global store; lazily scans @content\/@ on first use if 'initContent' was not called.
getStore :: IO ContentStore
getStore = do
    ref <- readIORef contentStoreRef
    case ref of
        Just store -> pure store
        Nothing -> do
            store <- loadContent contentRoot
            writeIORef contentStoreRef (Just store)
            pure store

-- | Look up one document by @id@.
-- Aborts with HTTP 404 when missing or 'fromMarkdown' rejects it.
getContent :: ContentItem a => Text -> Action a
getContent want = do
    store <- liftIO getStore
    case findDocById want (storeDocs store) of
        Just md -> maybe abort404 pure (fromMarkdown md)
        Nothing -> abort404

-- | All items under a content tree, newest first.
getContentSub :: ContentItem a => Text -> Action [a]
getContentSub bank = do
    store <- liftIO getStore
    pure $ mapMaybe fromMarkdown $ docsInBank bank $ storeDocs store

-- | Every item the type accepts, newest first.
getContentAll :: ContentItem a => Action [a]
getContentAll = do
    store <- liftIO getStore
    pure $ mapMaybe fromMarkdown $ allDocs $ storeDocs store

-- | Relative path under the content root.
docPath :: MarkdownDoc -> FilePath
docPath = mdPath

docFrontmatter :: MarkdownDoc -> Map Text Text
docFrontmatter = mdFrontmatter

docBody :: MarkdownDoc -> Html
docBody = mdBody

-- | Frontmatter @lang@.
docLang :: MarkdownDoc -> Maybe Text
docLang = Map.lookup "lang" . mdFrontmatter

-- | Frontmatter @id@, else path stem under the content root.
docId :: MarkdownDoc -> Text
docId = idFor ""

-- | Title: frontmatter @title@.
docTitle :: MarkdownDoc -> Text
docTitle md =
    fromMaybe (fromMaybe filename (h1Text (LH.renderHtml (mdBody md)))) $
        Map.lookup "title" (mdFrontmatter md)
  where
    filename = T.pack $ dropExtension $ fileNameOf (mdPath md)

fileNameOf :: FilePath -> FilePath
fileNameOf p = reverse $ takeWhile (/= '/') $ reverse p

-- | Frontmatter @date@ → file mtime when absent or unparseable
-- (a warning is printed at load time for unparseable values).
docDate :: MarkdownDoc -> UTCTime
docDate md =
    fromMaybe (mdMtime md) $
        Map.lookup "date" (mdFrontmatter md)
            >>= parseDateYMD

-- | Machine-readable UTC timestamp: @YYYY-MM-DDTHH:MM:SS@ (UTC by construction,
-- no zone suffix). For @datetime@ attributes, schema.org, sitemap @lastmod@, etc.
dateToText :: UTCTime -> Text
dateToText = T.pack . formatTime defaultTimeLocale "%Y-%m-%dT%H:%M:%S"

 ----------------------------------------------------------------------
-- Pure queries
----------------------------------------------------------------------

-- | First document (date desc) whose 'docId' matches.
findDocById :: Text -> [MarkdownDoc] -> Maybe MarkdownDoc
findDocById want docs =
    find (\md -> docId md == want) (allDocs docs)

-- | Documents under a content tree, date desc.
docsInBank :: Text -> [MarkdownDoc] -> [MarkdownDoc]
docsInBank bank docs =
    filter (matchesBank bank) (allDocs docs)

-- | All documents, date desc.
allDocs :: [MarkdownDoc] -> [MarkdownDoc]
allDocs = sortOn (Down . docDate)

 ----------------------------------------------------------------------
-- Parsing
----------------------------------------------------------------------

-- | Split simple @---@ frontmatter from the markdown body.
-- Without a leading delimiter the whole input is the body.
parseFrontmatter :: Text -> (Map Text Text, Text)
parseFrontmatter raw =
    case T.lines raw of
        (first : rest)
            | T.strip first == "---" ->
                let (fmLines, bodyLines) = break (\l -> T.strip l == "---") rest
                    fm = Map.fromList $ mapMaybe parseFmLine fmLines
                    body = T.unlines $ drop 1 bodyLines
                in (fm, body)
        _ -> (Map.empty, raw)
  where
    parseFmLine line =
        case T.breakOn ":" line of
            (k, v)
                | not (T.null v) && not (T.null (T.strip k)) ->
                    Just (T.strip k, stripValue (T.drop 1 v))
            _ -> Nothing
    stripValue v =
        let s = T.strip v
        in if T.isPrefixOf "\"" s && T.isSuffixOf "\"" s && T.length s >= 2
              then T.drop 1 (T.dropEnd 1 s)
              else s

-- | Build a 'MarkdownDoc' from raw file contents.
parseMarkdownDoc :: FilePath -> Text -> UTCTime -> MarkdownDoc
parseMarkdownDoc relPath raw mtime =
    let (fm, body) = parseFrontmatter raw
    in MarkdownDoc
        { mdPath        = normalise relPath
        , mdFrontmatter = fm
        , mdBody        = renderMarkdown relPath body
        , mdMtime       = mtime
        }

renderMarkdown :: FilePath -> Text -> Html
renderMarkdown src txt =
    case runIdentity
            (commonmarkWith (defaultSyntaxSpec <> pipeTableSpec) src txt)
            :: Either CM.ParseError (CM.Html ()) of
        Right h -> Html (TL.toStrict (CMH.renderHtml h))
        Left _  -> escapeHtml txt

 ----------------------------------------------------------------------
-- Internal
----------------------------------------------------------------------

storeDocs :: ContentStore -> [MarkdownDoc]
storeDocs (ContentStore docs) = docs

matchesBank :: Text -> MarkdownDoc -> Bool
matchesBank bank md = normalise (T.unpack bank) `isPrefixOf` mdPath md

-- | Frontmatter @id@, else path relative to @bank@ with extension stripped.
idFor :: Text -> MarkdownDoc -> Text
idFor bank md =
    case Map.lookup "id" (mdFrontmatter md) of
        Just s  -> s
        Nothing -> T.pack $ normalise $ dropExtension rel
  where
    rel = fromMaybe (mdPath md) $ stripBank (T.unpack bank) (mdPath md)

stripBank :: FilePath -> FilePath -> Maybe FilePath
stripBank b p
    | null b    = Just p
    | otherwise =
        let b' = normalise b
            p' = normalise p
        in if b' `isPrefixOf` p'
              then Just $ dropWhile (== '/') $ drop (length b') p'
              else Nothing

abort404 :: Action a
abort404 = do
    status status404
    html (TL.fromStrict (LH.renderHtml error404View))
    finish

loadDoc :: FilePath -> FilePath -> IO MarkdownDoc
loadDoc root path = do
    raw <- readFileText path
    mtime <- getModificationTime path
    let md = parseMarkdownDoc (makeRelative root path) raw mtime
    case Map.lookup "date" (mdFrontmatter md) of
        Just v | Nothing <- parseDateYMD v ->
            hPutStrLn stderr $
                "Lurk.Content: unparseable date " ++ show (T.unpack v)
                    ++ " in " ++ mdPath md ++ " — falling back to file mtime"
        _ -> pure ()
    pure md

listMarkdownFiles :: FilePath -> IO [FilePath]
listMarkdownFiles root = go ""
  where
    go rel = do
        let dir = if null rel then root else root </> rel
        entries <- listDirectory dir
        fmap concat $ mapM (visit dir rel) entries

    visit dir rel name = do
        let path = dir </> name
            childRel = if null rel then name else rel </> name
        isDir <- doesDirectoryExist path
        if isDir
            then go childRel
            else pure [path | isMarkdown name]

isMarkdown :: FilePath -> Bool
isMarkdown name =
    let lower = map toLower name
    in ".md" `isSuffixOf` lower || ".markdown" `isSuffixOf` lower

readFileText :: FilePath -> IO Text
readFileText path = do
    raw <- readFile path
    length raw `seq` pure (T.pack raw)

-- | Parse a frontmatter date. Accepted formats (input is stripped first):
--
-- * @YYYY-MM-DD@ → midnight UTC
-- * @YYYY-MM-DD HH:MM@
-- * @YYYY-MM-DD HH:MM:SS@
-- * @YYYY-MM-DDTHH:MM:SS@
-- * @YYYY-MM-DDTHH:MM:SS±HH:MM@ → converted to UTC
-- * @YYYY-MM-DD HH:MM UTC±HH:MM@ → converted to UTC
parseDateYMD :: Text -> Maybe UTCTime
parseDateYMD t =
    parseTimeM True defaultTimeLocale "%Y-%m-%dT%H:%M:%S%z" s
        <|> parseTimeM True defaultTimeLocale "%Y-%m-%dT%H:%M:%S" s
        <|> parseTimeM True defaultTimeLocale "%Y-%m-%d %H:%M UTC%z" s
        <|> parseTimeM True defaultTimeLocale "%Y-%m-%d %H:%M:%S" s
        <|> parseTimeM True defaultTimeLocale "%Y-%m-%d %H:%M" s
        <|> parseTimeM True defaultTimeLocale "%Y-%m-%d" s
  where
    s = T.unpack $ T.strip t

-- | First @\<h1\>…\<\/h1\>@ text content (tags stripped).
h1Text :: Text -> Maybe Text
h1Text htmlSrc =
    case T.breakOn "<h1" htmlSrc of
        (_, rest)
            | T.null rest -> Nothing
            | otherwise ->
                let afterTag = T.drop 1 $ T.dropWhile (/= '>') rest
                    (inner, _) = T.breakOn "</h1" afterTag
                    text = T.strip (stripTags inner)
                in if T.null text then Nothing else Just text
  where
    stripTags t = T.concat $ go (T.splitOn "<" t)
    go [] = []
    go (chunk : rest) =
        case T.breakOn ">" chunk of
            (_, after) | not (T.null after) -> go (T.drop 1 after : rest)
            _ -> chunk : concatMap (\r -> go [r]) rest
