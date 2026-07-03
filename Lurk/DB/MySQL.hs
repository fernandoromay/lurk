{-# LANGUAGE MultiParamTypeClasses #-}
{-# LANGUAGE TypeFamilies #-}
{-# LANGUAGE ScopedTypeVariables #-}
module Lurk.DB.MySQL
    ( MySQLProvider(..)
    , MySQLConn(..)
    , newMySQLPool
    ) where

import Data.Pool (Pool, withResource, destroyAllResources)
import qualified Data.Pool as Pool
import Data.Int (Int64)
import Data.Text (Text)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.ByteString (ByteString)
import qualified Data.ByteString.Char8 as BS
import Database.MySQL.Simple (Connection)
import qualified Database.MySQL.Simple as MySQL
import Database.MySQL.Simple.QueryParams (QueryParams(..))
import Database.MySQL.Simple.QueryResults (QueryResults(..))
import Database.MySQL.Simple.Result (Result(..))
import Database.MySQL.Simple.Param (Param(..))
import Database.MySQL.Simple.Field (fieldType)
import Database.MySQL.Base.Types (Type(..))
import qualified Database.MySQL.Base as MySQLBase
import Lurk.DB.Core (DatabaseProvider(..), Query(..), FromRow(..), ToRow(..), SqlValue(..))
import Lurk.DB.Config (DbConfig(..))

-- | MySQL database provider (pool-backed).
newtype MySQLProvider = MySQLProvider (Pool Connection)

-- | A single MySQL connection, used inside transactions.
newtype MySQLConn = MySQLConn Connection

-- | Create a connection pool for MySQL.
newMySQLPool :: DbConfig -> IO MySQLProvider
newMySQLPool cfg = do
    let connInfo = MySQLBase.defaultConnectInfo
            { MySQLBase.connectHost = T.unpack (fromMaybe "localhost" (dbHost cfg))
            , MySQLBase.connectPort = fromIntegral (fromMaybe 3306 (dbPort cfg))
            , MySQLBase.connectUser = T.unpack (fromMaybe "root" (dbUser cfg))
            , MySQLBase.connectPassword = T.unpack (fromMaybe "" (dbPassword cfg))
            , MySQLBase.connectDatabase = T.unpack (fromMaybe "lurk" (dbName cfg))
            }
    pool <- Pool.newPool $ Pool.defaultPoolConfig
        (MySQLBase.connect connInfo)
        MySQLBase.close
        300
        (fromIntegral (dbPoolSize cfg))
    pure (MySQLProvider pool)

instance DatabaseProvider MySQLProvider where
    type Conn MySQLProvider = MySQLConn

    query (MySQLProvider pool) q params = withResource pool $ \conn ->
        queryConn conn q params

    execute (MySQLProvider pool) q params = withResource pool $ \conn ->
        executeConn conn q params

    withConnection (MySQLProvider pool) action = withResource pool (action . MySQLConn)

    closeProvider (MySQLProvider pool) = destroyAllResources pool

    schemaMigrationsDDL _ = "id INT AUTO_INCREMENT PRIMARY KEY, file VARCHAR(255) NOT NULL UNIQUE, applied_at VARCHAR(255) NOT NULL"

instance DatabaseProvider MySQLConn where
    type Conn MySQLConn = MySQLConn

    query (MySQLConn conn) = queryConn conn
    execute (MySQLConn conn) = executeConn conn
    withConnection sc action = action sc
    closeProvider _ = pure ()

    schemaMigrationsDDL _ = "id INT AUTO_INCREMENT PRIMARY KEY, file VARCHAR(255) NOT NULL UNIQUE, applied_at VARCHAR(255) NOT NULL"

----------------------------------------------------------------------
-- Connection-level operations (shared by pool and single-conn)
----------------------------------------------------------------------

queryConn :: (FromRow row, ToRow params) => Connection -> Query -> params -> IO [row]
queryConn conn q params = do
    let q' = MySQL.Query (TE.encodeUtf8 (unQuery q))
    rows <- MySQL.query conn q' (MySQLParams (toRow params))
    pure $ map (\(MySQLRow vals) -> case fromRow vals of
        Left err -> error $ "row parse error: " ++ err
        Right row -> row) rows

executeConn :: ToRow params => Connection -> Query -> params -> IO Int64
executeConn conn q params = do
    let q' = MySQL.Query (TE.encodeUtf8 (unQuery q))
    n <- MySQL.execute conn q' (MySQLParams (toRow params))
    pure n

----------------------------------------------------------------------
-- Bridge: Core.SqlValue → mysql-simple parameters
----------------------------------------------------------------------

newtype MySQLParams = MySQLParams [SqlValue]

instance QueryParams MySQLParams where
    renderParams (MySQLParams vs) = map sqlValueToAction vs

sqlValueToAction :: SqlValue -> MySQL.Action
sqlValueToAction SqlNull = render (Nothing :: Maybe Int)
sqlValueToAction (SqlInt n) = render n
sqlValueToAction (SqlDouble d) = render d
sqlValueToAction (SqlText t) = render t
sqlValueToAction (SqlByteString bs) = render (MySQL.Binary bs)
sqlValueToAction (SqlBool b) = render b
sqlValueToAction (SqlLocalTime t) = render (show t)

----------------------------------------------------------------------
-- Bridge: mysql-simple results → Core.SqlValue
----------------------------------------------------------------------

newtype MySQLRow = MySQLRow [SqlValue]

instance QueryResults MySQLRow where
    convertResults fields mbs = MySQLRow (zipWith fieldToSqlValue fields mbs)

fieldToSqlValue :: MySQL.Field -> Maybe ByteString -> SqlValue
fieldToSqlValue _ Nothing = SqlNull
fieldToSqlValue f (Just bs) = case fieldType f of
    Null        -> SqlNull
    Tiny        -> SqlInt (fromIntegral (read (BS.unpack bs) :: Int))
    Short       -> SqlInt (fromIntegral (read (BS.unpack bs) :: Int))
    Long        -> SqlInt (fromIntegral (read (BS.unpack bs) :: Int))
    LongLong    -> SqlInt (fromIntegral (read (BS.unpack bs) :: Int))
    Int24       -> SqlInt (fromIntegral (read (BS.unpack bs) :: Int))
    Float       -> SqlDouble (read (BS.unpack bs))
    Double      -> SqlDouble (read (BS.unpack bs))
    NewDecimal  -> SqlDouble (read (BS.unpack bs))
    Decimal     -> SqlDouble (read (BS.unpack bs))
    VarChar     -> SqlText (TE.decodeUtf8 bs)
    String      -> SqlText (TE.decodeUtf8 bs)
    Enum        -> SqlText (TE.decodeUtf8 bs)
    Set         -> SqlText (TE.decodeUtf8 bs)
    Json        -> SqlText (TE.decodeUtf8 bs)
    Blob        -> SqlByteString bs
    TinyBlob    -> SqlByteString bs
    MediumBlob  -> SqlByteString bs
    LongBlob    -> SqlByteString bs
    Bit         -> SqlBool (bs /= "0")
    Timestamp   -> SqlText (TE.decodeUtf8 bs)
    DateTime    -> SqlText (TE.decodeUtf8 bs)
    Date        -> SqlText (TE.decodeUtf8 bs)
    Time        -> SqlText (TE.decodeUtf8 bs)
    Year        -> SqlText (TE.decodeUtf8 bs)
    NewDate     -> SqlText (TE.decodeUtf8 bs)
    _           -> SqlText (TE.decodeUtf8 bs)
