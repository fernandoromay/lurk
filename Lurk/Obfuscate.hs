module Lurk.Obfuscate
    ( Obfuscate(..)
    ) where

import Data.Text (Text)
import qualified Data.Text as T
import Lurk.Html (Html(..))

class Obfuscate a where
    -- | Obfuscate content for bots. True = bot (return empty), False = human (return original).
    obfuscate :: Bool -> a -> a

instance Obfuscate Text where
    obfuscate True  _ = T.empty
    obfuscate False t = t

instance Obfuscate Html where
    obfuscate True  _       = Html T.empty
    obfuscate False (Html t) = Html t
