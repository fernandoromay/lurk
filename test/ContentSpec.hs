{-# LANGUAGE DeriveAnyClass #-}
{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE OverloadedRecordDot #-}
module ContentSpec (tests) where

import Prelude hiding (id)

import Test.Tasty
import Test.Tasty.HUnit

import Data.Map qualified as Map
import Data.Text (Text)
import Data.Text qualified as T
import Data.Time (UTCTime(..), fromGregorian)
import GHC.Generics (Generic)

import Lurk.Content
import Lurk.Html (Html, renderHtml)

data Note = Note
    { id     :: Text
    , title  :: Text
    , date   :: UTCTime
    , body   :: Html
    , author :: Maybe Text
    }
    deriving (Generic, ContentItem)

data Strict = Strict
    { id     :: Text
    , author :: Text
    }
    deriving (Generic, ContentItem, Eq, Show)

tests :: TestTree
tests = testGroup "Lurk.Content"
    [ testDocId
    , testFromMarkdown
    , testQueries
    , testParsing
    , testDateToText
    ]

 ----------------------------------------------------------------------
-- docId
----------------------------------------------------------------------

testDocId :: TestTree
testDocId = testGroup "docId"
    [ testCase "frontmatter id wins" $ do
        let md = mkDoc "blog/en/foo.md" [("id", "hello"), ("title", "T")] "body"
        docId md @?= "hello"
    , testCase "path stem when no id" $ do
        let md = mkDoc "blog/en/foo.md" [] "body"
        docId md @?= "blog/en/foo"
    , testCase "path stem drops .markdown" $ do
        let md = mkDoc "blog/en/foo.markdown" [] "body"
        docId md @?= "blog/en/foo"
    ]

 ----------------------------------------------------------------------
-- fromMarkdown (generic default)
----------------------------------------------------------------------

testFromMarkdown :: TestTree
testFromMarkdown = testGroup "fromMarkdown"
    [ testCase "decodes id, title, date, body, optional author" $ do
        let md = mkDoc "blog/en/a.md"
                [ ("id", "a")
                , ("title", "Alpha")
                , ("date", "2026-01-15")
                , ("author", "Fernando")
                ]
                "Hello *world*"
        case fromMarkdown md :: Maybe Note of
            Nothing -> assertFailure "expected Just Note"
            Just n -> do
                n.id @?= "a"
                n.title @?= "Alpha"
                n.date @?= UTCTime (fromGregorian 2026 1 15) 0
                n.author @?= Just "Fernando"
                assertBool "body rendered" $
                    not (T.null (renderHtml n.body))
    , testCase "optional author missing is Nothing" $ do
        let md = mkDoc "blog/en/a.md" [("id", "a"), ("title", "T")] "x"
        case fromMarkdown md :: Maybe Note of
            Nothing -> assertFailure "expected Just Note"
            Just n -> n.author @?= Nothing
    , testCase "required field missing fails" $ do
        let md = mkDoc "blog/en/a.md" [("id", "a")] "x"
        fromMarkdown md @?= (Nothing :: Maybe Strict)
    , testCase "date falls back to mtime when absent" $ do
        let mtime = UTCTime (fromGregorian 2020 6 1) 0
            md = (mkDoc "blog/en/a.md" [("id", "a"), ("title", "T")] "x")
                    { mdMtime = mtime }
        case fromMarkdown md :: Maybe Note of
            Nothing -> assertFailure "expected Just Note"
            Just n -> n.date @?= mtime
    , testCase "date accepts YYYY-MM-DD HH:MM" $ do
        let md = mkDoc "blog/en/a.md"
                [ ("id", "a")
                , ("title", "T")
                , ("date", "2026-01-15 14:30")
                ]
                "x"
        case fromMarkdown md :: Maybe Note of
            Nothing -> assertFailure "expected Just Note"
            Just n -> n.date @?= UTCTime (fromGregorian 2026 1 15) (14 * 3600 + 30 * 60)
    , testCase "date accepts YYYY-MM-DD HH:MM:SS" $ do
        let md = mkDoc "blog/en/a.md"
                [ ("id", "a"), ("title", "T"), ("date", "2026-01-15 14:30:05") ]
                "x"
        case fromMarkdown md :: Maybe Note of
            Nothing -> assertFailure "expected Just Note"
            Just n -> n.date @?= UTCTime (fromGregorian 2026 1 15) (14 * 3600 + 30 * 60 + 5)
    , testCase "date accepts YYYY-MM-DDTHH:MM:SS" $ do
        let md = mkDoc "blog/en/a.md"
                [ ("id", "a"), ("title", "T"), ("date", "2026-01-15T14:30:05") ]
                "x"
        case fromMarkdown md :: Maybe Note of
            Nothing -> assertFailure "expected Just Note"
            Just n -> n.date @?= UTCTime (fromGregorian 2026 1 15) (14 * 3600 + 30 * 60 + 5)
    , testCase "date accepts offset and converts to UTC" $ do
        let md = mkDoc "blog/en/a.md"
                [ ("id", "a"), ("title", "T"), ("date", "2026-12-09T07:44:00-06:00") ]
                "x"
        case fromMarkdown md :: Maybe Note of
            Nothing -> assertFailure "expected Just Note"
            Just n -> n.date @?= UTCTime (fromGregorian 2026 12 9) (13 * 3600 + 44 * 60)
    , testCase "date accepts YYYY-MM-DD HH:MM UTC±HH:MM" $ do
        let md = mkDoc "blog/en/a.md"
                [ ("id", "a"), ("title", "T"), ("date", "2026-12-09 07:44 UTC-06:00") ]
                "x"
        case fromMarkdown md :: Maybe Note of
            Nothing -> assertFailure "expected Just Note"
            Just n -> n.date @?= UTCTime (fromGregorian 2026 12 9) (13 * 3600 + 44 * 60)
    , testCase "date rejects garbage, falls back to mtime" $ do
        let mtime = UTCTime (fromGregorian 2020 6 1) 0
            md = (mkDoc "blog/en/a.md"
                    [("id", "a"), ("title", "T"), ("date", "not a date")] "x")
                    { mdMtime = mtime }
        case fromMarkdown md :: Maybe Note of
            Nothing -> assertFailure "expected Just Note"
            Just n -> n.date @?= mtime
    ]

 ----------------------------------------------------------------------
-- Pure queries
----------------------------------------------------------------------

testQueries :: TestTree
testQueries = testGroup "queries"
    [ testCase "findDocById matches id" $ do
        let docs = [docA, docB, docC]
        fmap docId (findDocById "b" docs) @?= Just "b"
    , testCase "findDocById miss is Nothing" $
        fmap docId (findDocById "nope" [docA, docB]) @?= Nothing
    , testCase "docsInBank filters prefix, date desc" $ do
        map docId (docsInBank "blog/en/" [docA, docB, docC]) @?= ["b", "a"]
    , testCase "docsInBank other lang" $
        map docId (docsInBank "blog/es/" [docA, docB, docC]) @?= ["c"]
    , testCase "allDocs sorts date desc" $
        map docId (allDocs [docA, docB, docC]) @?= ["c", "b", "a"]
    ]
  where
    docA = mkDoc "blog/en/a.md" [("id", "a"), ("date", "2026-01-01"), ("title", "A")] "a"
    docB = mkDoc "blog/en/b.md" [("id", "b"), ("date", "2026-02-01"), ("title", "B")] "b"
    docC = mkDoc "blog/es/c.md" [("id", "c"), ("date", "2026-03-01"), ("title", "C")] "c"

 ----------------------------------------------------------------------
-- Parsing
----------------------------------------------------------------------

testParsing :: TestTree
testParsing = testGroup "parseFrontmatter"
    [ testCase "id key extracted" $ do
        let (fm, _) = parseFrontmatter "---\nid: foo\ntitle: Bar\n---\n\nbody"
        Map.lookup "id" fm @?= Just "foo"
        Map.lookup "title" fm @?= Just "Bar"
    , testCase "quoted value stripped" $ do
        let (fm, _) = parseFrontmatter "---\nid: \"foo\"\n---\n"
        Map.lookup "id" fm @?= Just "foo"
    , testCase "no frontmatter" $ do
        let (fm, body) = parseFrontmatter "just text"
        fm @?= Map.empty
        body @?= "just text"
    ]

 ----------------------------------------------------------------------
-- dateToText
----------------------------------------------------------------------

testDateToText :: TestTree
testDateToText = testGroup "dateToText"
    [ testCase "renders YYYY-MM-DDTHH:MM:SS" $
        dateToText (UTCTime (fromGregorian 2026 12 9) (13 * 3600 + 44 * 60 + 5))
            @?= "2026-12-09T13:44:05"
    , testCase "midnight renders 00:00:00" $
        dateToText (UTCTime (fromGregorian 2026 1 15) 0)
            @?= "2026-01-15T00:00:00"
    , testCase "round-trips through parseDateYMD" $
        fmap dateToText (parseDateYMD "2026-12-09T07:44:00-06:00")
            @?= Just "2026-12-09T13:44:00"
    ]

 ----------------------------------------------------------------------
-- Helpers
----------------------------------------------------------------------

mkDoc :: FilePath -> [(Text, Text)] -> Text -> MarkdownDoc
mkDoc path pairs body = parseMarkdownDoc path raw epoch
  where
    raw = T.unlines $
        ["---"]
        <> [k <> ": " <> v | (k, v) <- pairs]
        <> ["---", "", body]
    epoch = UTCTime (fromGregorian 1970 1 1) 0
