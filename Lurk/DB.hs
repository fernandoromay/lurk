{-# LANGUAGE CPP #-}
module Lurk.DB
    ( -- * Configuration
      DbBackend(..)
    , DbConfig(..)
    , sqliteConfig
    , postgresConfig
      -- * Typeclasses
    , DatabaseProvider(..)
    , FromRow(..)
    , ToRow(..)
    , FromField(..)
    , ToField(..)
      -- * SQL values
    , SqlValue(..)
      -- * Query
    , Query(..)
      -- * Combinators
    , field
      -- * Wrappers
    , Only(..)
      -- * Connection Pool
    , destroyPool
      -- * Transactions
    , withTransaction
      -- * Errors
    , DbError(..)
    , throwDbError
    , catchDbError
    , handleSqlError
    , formatDbError
      -- * Query Logging
    , QueryLog(..)
    , QueryLogger
    , defaultQueryLogger
    , silentLogger
      -- * Migrations
    , Migration(..)
    , migrate
    , rollback
    , migrations
      -- * Template Haskell
    , deriveFromRow
    , camelToSnake
    , stripPrefix
      -- * QuasiQuoter
    , lurkSQL
#ifdef SQLITE_ENABLED
      -- * SQLite backend
    , SqliteProvider
    , SqliteConn
    , newSqlitePool
#endif
#ifdef MYSQL_ENABLED
      -- * MySQL backend
    , MySQLProvider
    , MySQLConn
    , newMySQLPool
#endif
#ifdef POSTGRES_ENABLED
      -- * PostgreSQL backend
    , PostgresProvider
    , newPostgresPool
#endif
    ) where

import Lurk.DB.Core (DatabaseProvider(..), FromRow(..), ToRow(..), FromField(..), ToField(..), SqlValue(..), Query(..), field, Only(..))
import Lurk.DB.Config
import Lurk.DB.Error
import Lurk.DB.Log
import Lurk.DB.Migration
import Lurk.DB.Pool (destroyPool)
import Lurk.DB.TH (deriveFromRow, camelToSnake, stripPrefix)
import Lurk.DB.QQ (lurkSQL)
import Lurk.DB.Transaction (withTransaction)
#ifdef SQLITE_ENABLED
import Lurk.DB.SQLite (SqliteProvider, SqliteConn, newSqlitePool)
#endif
#ifdef MYSQL_ENABLED
import Lurk.DB.MySQL (MySQLProvider, MySQLConn, newMySQLPool)
#endif
#ifdef POSTGRES_ENABLED
import Lurk.DB.Postgres (PostgresProvider, newPostgresPool)
#endif
