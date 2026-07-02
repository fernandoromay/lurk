{-# LANGUAGE RecordWildCards #-}
module Lurk.Session.Middleware
    ( sessionMiddleware
    ) where

import Control.Concurrent.STM
import Data.ByteString.Char8 qualified as BC
import Data.CaseInsensitive qualified as CI
import Data.Map.Strict qualified as Map
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Time.Clock (getCurrentTime)
import Network.Wai (Middleware, Request(..))
import Network.Wai qualified as Wai
import System.Directory (doesFileExist, removeFile)
import System.Environment (lookupEnv)
import System.FilePath ((</>))

import Lurk.Session

-- | Internal header name used to pass session ID between middleware layers
sessionHeader :: CI.CI BC.ByteString
sessionHeader = CI.mk "X-Lurk-Session-Id"

-- | WAI middleware that manages sessions.
-- Reads/creates session ID from "_session_id" cookie.
-- Passes session ID downstream via internal header.
sessionMiddleware :: SessionStore -> Middleware
sessionMiddleware store app req respond = do
    let mCookieSid = parseSessionCookie req
    case mCookieSid of
        Just sid -> do
            sessions <- readTVarIO (storeSessions store)
            case Map.lookup sid sessions of
                Just sess -> do
                    now <- getCurrentTime
                    if isSessionExpired now sess
                        then do
                            atomically $ modifyTVar' (storeSessions store) (Map.delete sid)
                            removeSessionFile store sid
                            newSessionAndContinue store app req respond
                        else do
                            -- Rolling expiration: refresh idle expiry on every request
                            let refreshed = refreshIdleExp (storeIdleTimeout store) now sess
                            atomically $ modifyTVar' (storeSessions store) (Map.insert sid refreshed)
                            persistSession store refreshed
                            continueWithSession sid app req respond
                Nothing -> newSessionAndContinue store app req respond
        Nothing -> newSessionAndContinue store app req respond

-- | Parse _session_id from the Cookie header
parseSessionCookie :: Request -> Maybe SessionId
parseSessionCookie req = do
    cookieHeader <- lookup "Cookie" (requestHeaders req)
    let cookies = parseCookiesSimple cookieHeader
    TE.decodeUtf8 <$> lookup "_session_id" cookies

-- | Simple cookie parser: splits on "; "
parseCookiesSimple :: BC.ByteString -> [(BC.ByteString, BC.ByteString)]
parseCookiesSimple "" = []
parseCookiesSimple bs =
    let pairs = splitOn ';' bs
        trimmed = map parsePair pairs
    in [(k, v) | (k, v) <- trimmed, not (BC.null k)]
  where
    parsePair pair =
        let (k, rest) = BC.break (== '=') pair
            v = BC.drop 1 rest  -- drop the '=' separator
        in (BC.dropWhile (== ' ') k, v)
    splitOn _ "" = [""]
    splitOn c s =
        let (chunk, rest) = BC.break (== c) s
        in chunk : if BC.null rest then [] else splitOn c (BC.drop 1 rest)

-- | Continue processing with an existing session
continueWithSession :: SessionId -> Middleware
continueWithSession sid app req respond =
    let req' = req { requestHeaders = (sessionHeader, TE.encodeUtf8 sid) : requestHeaders req }
    in app req' respond

-- | Create a new session and continue processing
newSessionAndContinue :: SessionStore -> Middleware
newSessionAndContinue store app req respond = do
    now <- getCurrentTime
    sid <- newSessionId
    let (absExp, idleExp) = newSessionExps (storeMaxAge store) (storeIdleTimeout store) now
    let sess = Session
            { sessionId          = sid
            , sessionData        = Map.empty
            , sessionAbsoluteExp = absExp
            , sessionIdleExp     = idleExp
            }
    atomically $ modifyTVar' (storeSessions store) (Map.insert sid sess)
    isProduction <- (== Just "production") <$> lookupEnv "LURK_ENV"
    let secureFlag = if isProduction then "; Secure" else ""
    let req' = req { requestHeaders = (sessionHeader, TE.encodeUtf8 sid) : requestHeaders req }
    let cookieVal = BC.pack $ T.unpack $ "_session_id=" <> sid <> "; Path=/; SameSite=Lax; HttpOnly" <> secureFlag
    let respond' resp = respond $ Wai.mapResponseHeaders (("Set-Cookie", cookieVal) :) resp
    app req' respond'

-- | Remove session file from disk if store is FileStore (best-effort)
removeSessionFile :: SessionStore -> SessionId -> IO ()
removeSessionFile FileStore{..} sid = do
    let path = storeDir </> T.unpack sid
    exists <- doesFileExist path
    if exists then removeFile path else pure ()
removeSessionFile _ _ = pure ()
