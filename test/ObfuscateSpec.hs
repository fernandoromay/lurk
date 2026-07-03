module ObfuscateSpec (tests) where

import Test.Tasty
import Test.Tasty.HUnit

import Data.Text (Text)
import Lurk.Html (Html(..), renderHtml)
import Lurk.Obfuscate (Obfuscate(..))

tests :: TestTree
tests = testGroup "Lurk.Obfuscate"
    [ testTextObfuscate
    , testHtmlObfuscate
    ]

----------------------------------------------------------------------
-- Text
----------------------------------------------------------------------

testTextObfuscate :: TestTree
testTextObfuscate = testGroup "Text"
    [ testCase "human returns original text" $
        obfuscate False ("hello" :: Text) @?= "hello"
    , testCase "bot returns empty text" $
        obfuscate True ("hello" :: Text) @?= ""
    , testCase "human returns empty string unchanged" $
        obfuscate False ("" :: Text) @?= ""
    , testCase "bot on empty string returns empty" $
        obfuscate True ("" :: Text) @?= ""
    ]

----------------------------------------------------------------------
-- Html
----------------------------------------------------------------------

testHtmlObfuscate :: TestTree
testHtmlObfuscate = testGroup "Html"
    [ testCase "human returns original html" $ do
        let h = "<p>hello</p>" :: Html
        renderHtml (obfuscate False h) @?= "<p>hello</p>"
    , testCase "bot returns empty html" $
        renderHtml (obfuscate True ("<p>hello</p>" :: Html)) @?= ""
    , testCase "human returns empty html unchanged" $
        renderHtml (obfuscate False (Html "" :: Html)) @?= ""
    , testCase "bot on empty html returns empty" $
        renderHtml (obfuscate True (Html "" :: Html)) @?= ""
    ]
