module CloudflareSpec (tests) where

import Test.Tasty
import Test.Tasty.HUnit

import Data.Aeson qualified as Aeson
import Data.Either (isLeft)

import Lurk.Cloudflare (TurnstileResult(..))

tests :: TestTree
tests = testGroup "Lurk.Cloudflare"
    [ testTurnstileResultJSON
    ]

----------------------------------------------------------------------
-- TurnstileResult JSON decoding
----------------------------------------------------------------------

testTurnstileResultJSON :: TestTree
testTurnstileResultJSON = testGroup "TurnstileResult JSON"
    [ testCase "decodes successful response" $ do
        let json = "{\"success\":true,\"challenge_ts\":\"2026-01-15T10:30:00Z\",\"hostname\":\"example.com\",\"error-codes\":[],\"action\":\"login\",\"cdata\":\"session-123\"}"
        case Aeson.eitherDecode json of
            Left err -> assertFailure ("decode failed: " ++ err)
            Right result -> do
                assertEqual "success" True (success result)
                assertEqual "challenge_ts" (Just "2026-01-15T10:30:00Z") (challengeTs result)
                assertEqual "hostname" (Just "example.com") (hostname result)
                assertEqual "error-codes" [] (errorCodes result)
                assertEqual "action" (Just "login") (action result)
                assertEqual "cdata" (Just "session-123") (cdata result)
    , testCase "decodes failed response with error codes" $ do
        let json = "{\"success\":false,\"error-codes\":[\"invalid-input-response\"]}"
        case Aeson.eitherDecode json of
            Left err -> assertFailure ("decode failed: " ++ err)
            Right result -> do
                assertEqual "success" False (success result)
                assertEqual "error-codes" ["invalid-input-response"] (errorCodes result)
                assertEqual "challenge_ts" Nothing (challengeTs result)
                assertEqual "hostname" Nothing (hostname result)
    , testCase "decodes response with missing optional fields" $ do
        let json = "{\"success\":true,\"error-codes\":[]}"
        case Aeson.eitherDecode json of
            Left err -> assertFailure ("decode failed: " ++ err)
            Right result -> do
                assertEqual "success" True (success result)
                assertEqual "challenge_ts" Nothing (challengeTs result)
                assertEqual "hostname" Nothing (hostname result)
                assertEqual "action" Nothing (action result)
                assertEqual "cdata" Nothing (cdata result)
    , testCase "decodes response with multiple error codes" $ do
        let json = "{\"success\":false,\"error-codes\":[\"missing-input-secret\",\"invalid-input-response\"]}"
        case Aeson.eitherDecode json of
            Left err -> assertFailure ("decode failed: " ++ err)
            Right result ->
                assertEqual "error-codes" ["missing-input-secret", "invalid-input-response"] (errorCodes result)
    , testCase "fails on invalid JSON" $ do
        let json = "not json"
        assertBool "should fail" (isLeft (Aeson.eitherDecode json :: Either String TurnstileResult))
    , testCase "fails when success field missing" $ do
        let json = "{\"error-codes\":[]}"
        assertBool "should fail" (isLeft (Aeson.eitherDecode json :: Either String TurnstileResult))
    ]
