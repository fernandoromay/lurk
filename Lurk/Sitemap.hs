-- | Pure sitemap XML builder. Regenerate the whole file each build.
module Lurk.Sitemap
    ( SitemapUrl(..)
    , renderSitemap
    ) where

import Data.Text (Text)
import Data.Text qualified as T

data SitemapUrl = SitemapUrl
    { suLoc     :: Text
    , suLastMod :: Maybe Text  -- ^ Pre-formatted @YYYY-MM-DD@
    }
    deriving (Eq, Show)

-- | Minimal urlset XML document.
renderSitemap :: [SitemapUrl] -> Text
renderSitemap urls = T.unlines $
    [ "<?xml version=\"1.0\" encoding=\"UTF-8\"?>"
    , "<urlset xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\">"
    ]
    ++ concatMap entry urls
    ++ ["</urlset>"]
  where
    entry u =
        [ "  <url>"
        , "    <loc>" <> xmlEscape (suLoc u) <> "</loc>"
        ]
        ++ maybe [] (\d -> ["    <lastmod>" <> xmlEscape d <> "</lastmod>"]) (suLastMod u)
        ++ ["  </url>"]

xmlEscape :: Text -> Text
xmlEscape = T.concatMap esc
  where
    esc '<'  = "&lt;"
    esc '>'  = "&gt;"
    esc '&'  = "&amp;"
    esc '"'  = "&quot;"
    esc '\'' = "&apos;"
    esc c    = T.singleton c
