{-# LANGUAGE MultiParamTypeClasses #-}
{-# LANGUAGE TypeFamilies #-}
{-# LANGUAGE ScopedTypeVariables #-}
module Lurk.DB.Postgres
    ( PostgresProvider(..)
    , PostgresConn(..)
    , newPostgresPool
    ) where

import Data.Pool (Pool, withResource, destroyAllResources)
import qualified Data.Pool as Pool
import Data.Maybe (fromMaybe)
import Data.Int (Int64)
import Data.Text (Text)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import qualified Data.Text.Encoding.Error as TE
import Data.ByteString (ByteString)
import qualified Data.ByteString.Char8 as BS
import qualified Data.ByteString.Builder as Builder
import Database.PostgreSQL.Simple (Connection)
import qualified Database.PostgreSQL.Simple as PG
import qualified Database.PostgreSQL.Simple.Types as PG
import Database.PostgreSQL.Simple.ToRow (ToRow(..))
import qualified Database.PostgreSQL.Simple.ToField as PGTF
import Database.PostgreSQL.Simple.ToField (Action(..))
import Database.PostgreSQL.Simple.FromRow (FromRow(..), fieldWith)
import Database.PostgreSQL.Simple.FromField (FromField(..), Conversion(..), Field(..), ResultError(..), typeOid, returnError)
import Database.PostgreSQL.LibPQ (Oid(..))
import Lurk.DB.Core (DatabaseProvider(..), Query(..), SqlValue(..))
import qualified Lurk.DB.Core as Core
import Lurk.DB.Config (DbConfig(..))

-- | PostgreSQL database provider (pool-backed).
newtype PostgresProvider = PostgresProvider (Pool Connection)

-- | A single PostgreSQL connection, used inside transactions.
newtype PostgresConn = PostgresConn Connection

-- | Create a connection pool for PostgreSQL.
newPostgresPool :: DbConfig -> IO PostgresProvider
newPostgresPool cfg = do
    let connStr = BS.pack $ T.unpack $ T.unwords
            [ "host='" <> fromMaybe "localhost" (dbHost cfg) <> "'"
            , "port=" <> T.pack (show (fromMaybe 5432 (dbPort cfg)))
            , "dbname='" <> fromMaybe "lurk" (dbName cfg) <> "'"
            , "user='" <> fromMaybe "postgres" (dbUser cfg) <> "'"
            , "password='" <> fromMaybe "" (dbPassword cfg) <> "'"
            ]
    pool <- Pool.newPool $ Pool.defaultPoolConfig
        (PG.connectPostgreSQL connStr)
        PG.close
        300
        (fromIntegral (dbPoolSize cfg))
    pure (PostgresProvider pool)

instance DatabaseProvider PostgresProvider where
    type Conn PostgresProvider = PostgresConn

    query (PostgresProvider pool) q params = withResource pool $ \conn ->
        queryConn conn q params

    execute (PostgresProvider pool) q params = withResource pool $ \conn ->
        executeConn conn q params

    withConnection (PostgresProvider pool) action = withResource pool (action . PostgresConn)

    closeProvider (PostgresProvider pool) = destroyAllResources pool

    schemaMigrationsDDL _ = "id SERIAL PRIMARY KEY, file TEXT NOT NULL UNIQUE, applied_at TEXT NOT NULL"

instance DatabaseProvider PostgresConn where
    type Conn PostgresConn = PostgresConn

    query (PostgresConn conn) = queryConn conn
    execute (PostgresConn conn) = executeConn conn
    withConnection sc action = action sc
    closeProvider _ = pure ()

    schemaMigrationsDDL _ = "id SERIAL PRIMARY KEY, file TEXT NOT NULL UNIQUE, applied_at TEXT NOT NULL"

----------------------------------------------------------------------
-- Connection-level operations (shared by pool and single-conn)
----------------------------------------------------------------------

queryConn :: (Core.FromRow row, Core.ToRow params) => Connection -> Query -> params -> IO [row]
queryConn conn q params = do
    let q' = PG.Query (TE.encodeUtf8 (unQuery q))
    rows <- PG.query conn q' (Core.toRow params)
    pure $ map (\(PgRow vals) -> case Core.fromRow vals of
        Left err -> error $ "row parse error: " ++ err
        Right row -> row) rows

executeConn :: Core.ToRow params => Connection -> Query -> params -> IO Int64
executeConn conn q params = do
    let q' = PG.Query (TE.encodeUtf8 (unQuery q))
    PG.execute conn q' (Core.toRow params)

----------------------------------------------------------------------
-- Bridge: Core.SqlValue → postgresql-simple parameters
----------------------------------------------------------------------

-- We leverage the existing ToField a => ToRow [a] instance from postgresql-simple.
-- We just need a ToField instance for SqlValue.
instance PGTF.ToField SqlValue where
    toField SqlNull = Many [Plain (Builder.byteString "null")]
    toField (SqlInt n) = Escape (BS.pack (show n))
    toField (SqlDouble d) = Escape (BS.pack (show d))
    toField (SqlText t) = Escape (TE.encodeUtf8 t)
    toField (SqlByteString bs) = Escape bs
    toField (SqlBool b) = Many [Plain (Builder.byteString (if b then "true" else "false"))]
    toField (SqlLocalTime t) = Escape (BS.pack (show t))

----------------------------------------------------------------------
-- Bridge: postgresql-simple results → Core.SqlValue
----------------------------------------------------------------------

-- | Wrapper that makes [SqlValue] compatible with postgresql-simple's FromRow.
newtype PgRow = PgRow [SqlValue]

instance PG.FromRow PgRow where
    fromRow = PgRow <$> sequenceA (repeat (fieldWith fieldToSqlValue))

-- | Read a single field from a postgresql-simple result and convert to Core.SqlValue.
-- We use typeOid to determine how to parse the raw bytes.
fieldToSqlValue :: Field -> Maybe ByteString -> Conversion SqlValue
fieldToSqlValue _ Nothing = pure SqlNull
fieldToSqlValue f (Just bs) = do
    let Oid oid = typeOid f
        oidVal = fromIntegral oid :: Int
        decode = TE.decodeUtf8With TE.lenientDecode
    case oidVal of
        23   -> pure $ SqlInt (read (BS.unpack bs))
        20   -> pure $ SqlInt (read (BS.unpack bs))
        21   -> pure $ SqlInt (read (BS.unpack bs))
        700  -> pure $ SqlDouble (read (BS.unpack bs))
        701  -> pure $ SqlDouble (read (BS.unpack bs))
        1700 -> pure $ SqlDouble (read (BS.unpack bs))
        16   -> pure $ SqlBool (bs == "t")
        25   -> pure $ SqlText (decode bs)
        1043 -> pure $ SqlText (decode bs)
        17   -> pure $ SqlByteString bs
        1114 -> pure $ SqlText (decode bs)
        1184 -> pure $ SqlText (decode bs)
        _    -> pure $ SqlText (decode bs)
