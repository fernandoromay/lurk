module Lurk.Routes
    ( isSubpath
    , trailingSlash
    , RouteOption(..)
    , routeSettings
    , routePattern
    , hasCapture
    , matchCapture
    -- All languages
    , get
    , post
    , delete
    , put
    , patch
    -- Subset of languages
    , getSubset
    , postSubset
    , deleteSubset
    , putSubset
    , patchSubset
    -- Single route (no language)
    , getSingle
    , postSingle
    , deleteSingle
    , putSingle
    , patchSingle
    , redirect
    ) where

import Data.ByteString qualified as BS
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Text.Lazy qualified as TL
import Network.HTTP.Types (status301, Header)
import Network.Wai (rawPathInfo, rawQueryString, responseBuilder)
import Network.Wai qualified as Wai
import Network.Wai.Middleware.Static (staticPolicy, addBase)
import Network.Wai.Middleware.ForceSSL (forceSSL)
import System.Environment (lookupEnv)
import Lurk.Core (Action)
import qualified Lurk.Core
import Lurk.Routes.Security (securityHeaders, securityHeadersWith)
import Lurk.Request (request)
import Lurk.App (LurkApp)
import Lurk.Language (allLanguages, withLang)
import Web.Scotty (middleware, literal)
import Web.Scotty qualified as Scotty

-- | Redirect to the given path (strict 'Text').
--   Wraps Scotty's redirect which expects lazy 'Text'.
redirect :: Text -> Action a
redirect = Lurk.Core.redirect . TL.fromStrict

isSubpath :: T.Text -> T.Text -> Bool
isSubpath = T.isPrefixOf

-- Enforce trailing slashes on page routes via 301
-- Paths with a file extension are passed through unchanged
trailingSlash :: Wai.Middleware
trailingSlash app req respond
    | needsSlash = respond $ responseBuilder status301 [("Location", redirectTo)] mempty
    | otherwise = app req respond
  where
    method = Wai.requestMethod req
    rawPath = rawPathInfo req
    lastSeg = BS.takeWhileEnd (/= 47) rawPath -- 47 = '/'
    isAsset = BS.elem 46 lastSeg -- 46 = '.'
    needsSlash =
        method `elem` ["GET", "HEAD"]
        && not isAsset
        && not (BS.null rawPath)
        && BS.last rawPath /= 47
    redirectTo = rawPath <> "/" <> rawQueryString req

data RouteOption
    = TrailingSlashes       -- ^ Enforce trailing slashes
    | ForceSSL              -- ^ Redirect HTTP to HTTPS
    | ServeStatic FilePath  -- ^ Serve a dir of static assets
    | SecurityHeaders       -- ^ Add default security headers (X-Content-Type-Options, X-Frame-Options, etc.)
    | SecurityHeadersWith [Header]  -- ^ Security headers with custom overrides

-- | A smarter ForceSSL that only runs in production
smartForceSSL :: Wai.Middleware
smartForceSSL app req respond = do
    env <- lookupEnv "LURK_ENV"
    if env == Just "production"
        then forceSSL app req respond
        else app req respond

-- Apply a list of route-level settings
routeSettings :: [RouteOption] -> LurkApp
routeSettings = mapM_ apply
  where
    apply TrailingSlashes        = middleware trailingSlash
    apply ForceSSL               = middleware smartForceSSL
    apply (ServeStatic dir)      = middleware $ staticPolicy (addBase dir)
    apply SecurityHeaders        = middleware securityHeaders
    apply (SecurityHeadersWith h) = middleware (securityHeadersWith h)

-- | Build a route pattern: exact 'literal' when the path has no @:param@,
--   otherwise a function matcher that supports multi-segment captures.
routePattern :: T.Text -> Scotty.RoutePattern
routePattern pat
    | hasCapture pat = Scotty.function (matchCapture pat)
    | otherwise      = literal $ T.unpack pat

-- | True when any path segment starts with @:@ (e.g. @:slug@).
hasCapture :: T.Text -> Bool
hasCapture = any isCaptureSeg . patternSegs
  where
    isCaptureSeg s = case T.uncons s of
        Just (':', name) -> not $ T.null name
        _                -> False

-- | Split an absolute path pattern into segments, dropping the leading empty
--   piece produced by @T.split (=='/')@ on a path starting with @/@.
patternSegs :: T.Text -> [T.Text]
patternSegs pat = dropWhile T.null (T.split (== '/') pat)

-- | Drop a single trailing empty segment (artifact of a trailing slash).
dropTrailingEmpty :: [T.Text] -> [T.Text]
dropTrailingEmpty segs
    | not (null segs) && T.null (last segs) = init segs
    | otherwise = segs

-- | Match a capture pattern against a request's 'Wai.pathInfo'.
--   The final @:name@ segment consumes all remaining segments (joined with @/@);
--   earlier @:name@ segments consume exactly one. Trailing slashes on either
--   side are ignored so matching works with or without 'TrailingSlashes'.
matchCapture :: T.Text -> Wai.Request -> Maybe [Scotty.Param]
matchCapture pat req = go [] (dropTrailingEmpty $ patternSegs pat) (dropTrailingEmpty $ Wai.pathInfo req)
  where
    go acc [] [] = Just (reverse acc)
    go acc [] _  = Nothing
    go acc (p:ps) rs =
        case T.uncons p of
            Just (':', name) ->
                if null ps
                    then
                        if null rs
                            then Nothing
                            else Just (reverse ((name, T.intercalate "/" rs) : acc))
                    else case rs of
                        (r:rs') -> go ((name, r) : acc) ps rs'
                        []      -> Nothing
            _ ->
                case rs of
                    (r:rs') | p == r -> go acc ps rs'
                    _                -> Nothing

-- Single route (no language)
getSingle :: Text -> Action () -> LurkApp
getSingle path = Scotty.get (routePattern path)

postSingle :: Text -> Action () -> LurkApp
postSingle path = Scotty.post (routePattern path)

deleteSingle :: Text -> Action () -> LurkApp
deleteSingle path = Scotty.delete (routePattern path)

putSingle :: Text -> Action () -> LurkApp
putSingle path = Scotty.put (routePattern path)

patchSingle :: Text -> Action () -> LurkApp
patchSingle path = Scotty.patch (routePattern path)

-- Subset of languages
getSubset :: [lang] -> (lang -> Text) -> (lang -> Action ()) -> LurkApp
getSubset langs pathFn actionFn =
    mapM_ (\lang -> getSingle (pathFn lang) (actionFn lang)) langs

postSubset :: [lang] -> (lang -> Text) -> (lang -> Action ()) -> LurkApp
postSubset langs pathFn actionFn =
    mapM_ (\lang -> postSingle (pathFn lang) (actionFn lang)) langs

deleteSubset :: [lang] -> (lang -> Text) -> (lang -> Action ()) -> LurkApp
deleteSubset langs pathFn actionFn =
    mapM_ (\lang -> deleteSingle (pathFn lang) (actionFn lang)) langs

putSubset :: [lang] -> (lang -> Text) -> (lang -> Action ()) -> LurkApp
putSubset langs pathFn actionFn =
    mapM_ (\lang -> putSingle (pathFn lang) (actionFn lang)) langs

patchSubset :: [lang] -> (lang -> Text) -> (lang -> Action ()) -> LurkApp
patchSubset langs pathFn actionFn =
    mapM_ (\lang -> patchSingle (pathFn lang) (actionFn lang)) langs

-- All languages (path function)
get :: (Enum lang, Bounded lang)
    => (lang -> Text) -> ((?lang :: lang) => Action ()) -> LurkApp
get pathFn actionFn = getSubset allLanguages pathFn (`withLang` actionFn)

post :: (Enum lang, Bounded lang)
     => (lang -> Text) -> ((?lang :: lang) => Action ()) -> LurkApp
post pathFn actionFn = postSubset allLanguages pathFn (`withLang` actionFn)

delete :: (Enum lang, Bounded lang)
       => (lang -> Text) -> ((?lang :: lang) => Action ()) -> LurkApp
delete pathFn actionFn = deleteSubset allLanguages pathFn (`withLang` actionFn)

put :: (Enum lang, Bounded lang)
    => (lang -> Text) -> ((?lang :: lang) => Action ()) -> LurkApp
put pathFn actionFn = putSubset allLanguages pathFn (`withLang` actionFn)

patch :: (Enum lang, Bounded lang)
      => (lang -> Text) -> ((?lang :: lang) => Action ()) -> LurkApp
patch pathFn actionFn = patchSubset allLanguages pathFn (`withLang` actionFn)
