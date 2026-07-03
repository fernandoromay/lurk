-- | Generic connection pool operations.
-- Backend-specific pool creation lives in 'Lurk.DB.SQLite', 'Lurk.DB.Postgres', etc.
module Lurk.DB.Pool
    ( Pool
    , withPoolResource
    , destroyPool
    ) where

import Data.Pool (Pool, destroyAllResources, withResource)
import Lurk.DB.Core (DatabaseProvider)

-- | Run an action with a resource from the pool.
withPoolResource :: DatabaseProvider db => Pool db -> (db -> IO a) -> IO a
withPoolResource pool action = withResource pool action

-- | Destroy all connections in the pool.
destroyPool :: Pool db -> IO ()
destroyPool = destroyAllResources
