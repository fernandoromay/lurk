module RoutesSpec (tests) where

import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (Assertion, assertEqual, testCase, (@?=))

import Data.ByteString.Lazy qualified as BL
import Data.Text (Text)
import Data.Text.Encoding (decodeUtf8, encodeUtf8)
import Data.Text.Lazy qualified as TL
import Network.HTTP.Types (Status, status200, status301, status404)
import Network.Wai (Middleware, Request (..))
import Network.Wai.Test (SResponse (..), defaultRequest, request, runSession, setPath)
import Web.Scotty (ScottyM, pathParam, scottyApp, text)

import Lurk.Routes (getSingle, matchCapture, trailingSlash)

tests :: TestTree
tests = testGroup "Lurk.Routes"
    [ testGroup "matchCapture pure"
        [ testCase "single" $
            matchCapture "/content/:slug" (reqPath ["content","foo"]) @?= Just [("slug","foo")]
        , testCase "single trailing empty" $
            matchCapture "/content/:slug" (reqPath ["content","foo",""]) @?= Just [("slug","foo")]
        , testCase "multi" $
            matchCapture "/content/:slug" (reqPath ["content","category","article"]) @?= Just [("slug","category/article")]
        , testCase "multi trailing empty" $
            matchCapture "/content/:slug" (reqPath ["content","category","article",""]) @?= Just [("slug","category/article")]
        , testCase "es multi" $
            matchCapture "/es/content/:slug" (reqPath ["es","content","a","b",""]) @?= Just [("slug","a/b")]
        , testCase "mid-pattern one segment" $
            matchCapture "/something/:part/else" (reqPath ["something","foo","else"]) @?= Just [("part","foo")]
        , testCase "mid-pattern rejects multi" $
            matchCapture "/something/:part/else" (reqPath ["something","foo","bar","else"]) @?= Nothing
        , testCase "mid then final greedy" $
            matchCapture "/blog/:year/:slug" (reqPath ["blog","2026","a","b",""]) @?= Just [("year","2026"),("slug","a/b")]
        , testCase "empty slug" $
            matchCapture "/content/:slug" (reqPath ["content",""]) @?= Nothing
        , testCase "missing slug" $
            matchCapture "/content/:slug" (reqPath ["content"]) @?= Nothing
        ]
    , testGroup "capture via getSingle"
        [ testCase "single segment slug" $
            withApp detailApp "/content/foo" `respondsWith` ("foo", status200)
        , testCase "single segment slug with trailing slash" $
            withApp detailApp "/content/foo/" `respondsWith` ("foo", status200)
        , testCase "multi-segment slug" $
            withApp detailApp "/content/category/article" `respondsWith` ("category/article", status200)
        , testCase "multi-segment slug with trailing slash" $
            withApp detailApp "/content/category/article/" `respondsWith` ("category/article", status200)
        , testCase "lang-prefixed multi-segment slug" $
            withApp detailApp "/es/content/a/b/" `respondsWith` ("a/b", status200)
        , testCase "empty slug does not match" $
            assertStatus status404 =<< withApp detailApp "/content/"
        , testCase "missing slug does not match" $
            assertStatus status404 =<< withApp detailApp "/content"
        , testCase "wrong prefix does not match" $
            assertStatus status404 =<< withApp detailApp "/other/foo"
        ]
    , testGroup "mid-pattern captures"
        [ testCase "single segment matches" $
            withApp midApp "/something/foo/else" `respondsWith` ("foo", status200)
        , testCase "multi before fixed suffix does not match" $
            assertStatus status404 =<< withApp midApp "/something/foo/bar/else"
        , testCase "missing suffix does not match" $
            assertStatus status404 =<< withApp midApp "/something/foo"
        , testCase "year then greedy slug" $
            withApp midApp "/blog/2026/a/b/" `respondsWith` ("2026|a/b", status200)
        ]
    , testGroup "literal routes unchanged"
        [ testCase "root matches" $
            withApp listApp "/" `respondsWith` ("list", status200)
        , testCase "es root matches" $
            withApp listApp "/es/" `respondsWith` ("list", status200)
        , testCase "list path matches" $
            withApp listApp "/content/" `respondsWith` ("list", status200)
        , testCase "list registered first, detail still wins on slug" $
            withApp listApp "/content/foo/" `respondsWith` ("foo", status200)
        ]
    , testGroup "trailing slash middleware"
        [ testCase "redirects page path without slash" $ do
            res <- getWithMiddleware trailingSlash detailApp "/content/foo"
            assertEqual "status" status301 (simpleStatus res)
            assertEqual "location" (Just "/content/foo/") (lookup "Location" (simpleHeaders res))
        , testCase "serves multi-segment path when slash present" $
            withMiddleware trailingSlash detailApp "/content/category/article/"
                `respondsWith` ("category/article", status200)
        ]
    ]

detailApp :: ScottyM ()
detailApp = do
    getSingle "/content/:slug" $ do
        slug <- pathParam "slug"
        text (TL.fromStrict slug)
    getSingle "/es/content/:slug" $ do
        slug <- pathParam "slug"
        text (TL.fromStrict slug)

midApp :: ScottyM ()
midApp = do
    getSingle "/something/:part/else" $ do
        part <- pathParam "part"
        text (TL.fromStrict part)
    getSingle "/blog/:year/:slug" $ do
        year <- pathParam "year"
        slug <- pathParam "slug"
        text (TL.fromStrict year <> "|" <> TL.fromStrict slug)

listApp :: ScottyM ()
listApp = do
    getSingle "/content/" (text "list")
    getSingle "/" (text "list")
    getSingle "/es/" (text "list")
    getSingle "/content/:slug" $ do
        slug <- pathParam "slug"
        text (TL.fromStrict slug)

withApp :: ScottyM () -> Text -> IO SResponse
withApp routes path = do
    app <- scottyApp routes
    runSession (request (setPath defaultRequest (encodeUtf8 path))) app

withMiddleware :: Middleware -> ScottyM () -> Text -> IO SResponse
withMiddleware mw routes path = do
    app <- scottyApp routes
    runSession (request (setPath defaultRequest (encodeUtf8 path))) (mw app)

getWithMiddleware :: Middleware -> ScottyM () -> Text -> IO SResponse
getWithMiddleware = withMiddleware

respondsWith :: IO SResponse -> (Text, Status) -> Assertion
respondsWith action (body, st) = do
    res <- action
    assertEqual "body" body (decodeBody res)
    assertEqual "status" st (simpleStatus res)

assertStatus :: Status -> SResponse -> Assertion
assertStatus st res = assertEqual "status" st (simpleStatus res)

reqPath :: [Text] -> Request
reqPath segs = defaultRequest { pathInfo = segs }

decodeBody :: SResponse -> Text
decodeBody = decodeUtf8 . BL.toStrict . simpleBody
