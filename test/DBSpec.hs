{-# LANGUAGE CPP #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE RankNTypes #-}
{-# LANGUAGE ExplicitForAll #-}
module DBSpec (tests) where

import Test.Tasty
import Test.Tasty.HUnit
import Data.Text (Text)
import Lurk.DB.Core
import System.Directory (createDirectoryIfMissing)
import System.IO.Temp (withSystemTempDirectory)
import Control.Exception (SomeException, catch)
import System.FilePath ((</>))

import Lurk.DB.Config (DbConfig(..), sqliteConfig)
import Lurk.DB.Transaction (withTransaction)
import Lurk.DB.Migration (migrate)
#ifdef SQLITE_ENABLED
import Lurk.DB.SQLite (SqliteProvider, newSqlitePool)
#endif
#ifdef MYSQL_ENABLED
import Lurk.DB.MySQL (MySQLProvider, newMySQLPool)
import Lurk.DB.Config (mysqlConfig)
#endif
#ifdef POSTGRES_ENABLED
import Lurk.DB.Postgres (PostgresProvider, newPostgresPool)
import Lurk.DB.Config (postgresConfig)
#endif

----------------------------------------------------------------------
-- Backend-agnostic test harness type
----------------------------------------------------------------------

-- | A function that creates a temporary database, runs an action, and cleans up.
type WithTestDB = forall a. (forall db. (DatabaseProvider db, DatabaseProvider (Conn db)) => db -> IO a) -> IO a

----------------------------------------------------------------------
-- Per-backend harnesses
----------------------------------------------------------------------

-- | SQLite harness (always available when SQLITE_ENABLED).
#ifdef SQLITE_ENABLED
withTestDBSqlite :: WithTestDB
withTestDBSqlite action = withSystemTempDirectory "lurk-db-test" $ \dir -> do
    let dbPath = dir </> "test.db"
    provider <- newSqlitePool sqliteConfig { dbFile = Just dbPath }
    result <- action provider
    closeProvider provider
    pure result
#endif

#ifdef MYSQL_ENABLED
-- | MySQL harness.
withTestDBMy :: WithTestDB
withTestDBMy action = do
    let cfg = mysqlConfig
            { dbHost     = Just "localhost"
            , dbName     = Just "lurk_test"
            , dbUser     = Just "root"
            , dbPassword = Just ""
            }
    provider <- newMySQLPool cfg
    result <- action provider
    closeProvider provider
    pure result
#endif

#ifdef POSTGRES_ENABLED
-- | PostgreSQL harness.
withTestDBPg :: WithTestDB
withTestDBPg action = do
    let cfg = postgresConfig
            { dbHost = Just "localhost"
            , dbName = Just "lurk_test"
            , dbUser = Just "postgres"
            }
    provider <- newPostgresPool cfg
    result <- action provider
    closeProvider provider
    pure result
#endif

----------------------------------------------------------------------
-- CRUD tests (parameterized)
----------------------------------------------------------------------

testCRUDWith :: WithTestDB -> TestTree
testCRUDWith withDB = testGroup "CRUD"
    [ testCase "insert and query single row" $ withDB $ \provider -> do
        execute provider "CREATE TABLE posts (id INTEGER PRIMARY KEY, title TEXT NOT NULL, content TEXT)" ()
        execute provider "INSERT INTO posts (title, content) VALUES (?, ?)" ("Hello" :: Text, "World" :: Text)
        rows <- query provider "SELECT id, title, content FROM posts" () :: IO [(Int, Text, Text)]
        length rows @?= 1
        let (pid, t, c) = head rows
        t @?= "Hello"
        c @?= "World"
        pid @?= 1
    , testCase "insert multiple rows" $ withDB $ \provider -> do
        execute provider "CREATE TABLE posts (id INTEGER PRIMARY KEY, title TEXT NOT NULL, content TEXT)" ()
        execute provider "INSERT INTO posts (title, content) VALUES (?, ?)" ("Post 1" :: Text, "Content 1" :: Text)
        execute provider "INSERT INTO posts (title, content) VALUES (?, ?)" ("Post 2" :: Text, "Content 2" :: Text)
        execute provider "INSERT INTO posts (title, content) VALUES (?, ?)" ("Post 3" :: Text, "Content 3" :: Text)
        rows <- query provider "SELECT title FROM posts ORDER BY id" () :: IO [Only Text]
        map fromOnly rows @?= ["Post 1", "Post 2", "Post 3"]
    , testCase "update returns affected rows" $ withDB $ \provider -> do
        execute provider "CREATE TABLE posts (id INTEGER PRIMARY KEY, title TEXT NOT NULL)" ()
        execute provider "INSERT INTO posts (title) VALUES (?)" (Only ("old" :: Text))
        n <- execute provider "UPDATE posts SET title = ? WHERE title = ?" ("new" :: Text, "old" :: Text)
        n @?= 1
        rows <- query provider "SELECT title FROM posts" () :: IO [Only Text]
        map fromOnly rows @?= ["new"]
    , testCase "delete returns affected rows" $ withDB $ \provider -> do
        execute provider "CREATE TABLE posts (id INTEGER PRIMARY KEY, title TEXT NOT NULL)" ()
        execute provider "INSERT INTO posts (title) VALUES (?)" (Only ("doomed" :: Text))
        n <- execute provider "DELETE FROM posts WHERE title = ?" (Only ("doomed" :: Text))
        n @?= 1
        rows <- query provider "SELECT title FROM posts" () :: IO [Only Text]
        length rows @?= 0
    , testCase "query with WHERE clause" $ withDB $ \provider -> do
        execute provider "CREATE TABLE posts (id INTEGER PRIMARY KEY, title TEXT NOT NULL, published INTEGER)" ()
        execute provider "INSERT INTO posts (title, published) VALUES (?, ?)" ("draft" :: Text, 0 :: Int)
        execute provider "INSERT INTO posts (title, published) VALUES (?, ?)" ("live" :: Text, 1 :: Int)
        rows <- query provider "SELECT title FROM posts WHERE published = ?" (Only (1 :: Int)) :: IO [Only Text]
        map fromOnly rows @?= ["live"]
    , testCase "null values roundtrip" $ withDB $ \provider -> do
        execute provider "CREATE TABLE items (id INTEGER PRIMARY KEY, label TEXT)" ()
        execute provider "INSERT INTO items (label) VALUES (?)" (Only (Nothing :: Maybe Text))
        rows <- query provider "SELECT label FROM items" () :: IO [Only (Maybe Text)]
        map fromOnly rows @?= [Nothing :: Maybe Text]
    ]

----------------------------------------------------------------------
-- Transaction tests (parameterized)
----------------------------------------------------------------------

testTransactionsWith :: WithTestDB -> TestTree
testTransactionsWith withDB = testGroup "Transaction"
    [ testCase "commit persists data" $ withDB $ \provider -> do
        execute provider "CREATE TABLE posts (id INTEGER PRIMARY KEY, title TEXT NOT NULL, content TEXT)" ()
        withTransaction provider $ \db' -> do
            execute db' "INSERT INTO posts (title, content) VALUES (?, ?)" ("Committed" :: Text, "" :: Text)
        rows <- query provider "SELECT title FROM posts" () :: IO [Only Text]
        map fromOnly rows @?= ["Committed"]
    , testCase "rollback discards data" $ withDB $ \provider -> do
        execute provider "CREATE TABLE posts (id INTEGER PRIMARY KEY, title TEXT NOT NULL, content TEXT)" ()
        (withTransaction provider (\db' -> do
            execute db' "INSERT INTO posts (title, content) VALUES (?, ?)" ("Should Rollback" :: Text, "" :: Text)
            error "force rollback") :: IO ()) `catch` (\(_ :: SomeException) -> pure ())
        rows <- query provider "SELECT title FROM posts" () :: IO [Only Text]
        length rows @?= 0
    ]

----------------------------------------------------------------------
-- Migration tests (parameterized)
----------------------------------------------------------------------

testMigrationsWith :: WithTestDB -> TestTree
testMigrationsWith withDB = testGroup "Migration"
    [ testCase "creates table from SQL file" $ withSystemTempDirectory "lurk-migrate-test" $ \dir -> do
        let migrationsDir = dir </> "migrations"
        createDirectoryIfMissing True migrationsDir
        writeFile (migrationsDir </> "001_create_posts.sql")
            "CREATE TABLE posts (id INTEGER PRIMARY KEY, title TEXT NOT NULL);"
        withDB $ \provider -> do
            migrate provider migrationsDir
            execute provider "INSERT INTO posts (title) VALUES (?)" (Only ("test" :: Text))
            rows <- query provider "SELECT title FROM posts" () :: IO [Only Text]
            map fromOnly rows @?= ["test"]
    , testCase "idempotent — running twice is safe" $ withSystemTempDirectory "lurk-migrate-idempotent" $ \dir -> do
        let migrationsDir = dir </> "migrations"
        createDirectoryIfMissing True migrationsDir
        writeFile (migrationsDir </> "001_create_users.sql")
            "CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT NOT NULL);"
        withDB $ \provider -> do
            migrate provider migrationsDir
            migrate provider migrationsDir
            execute provider "INSERT INTO users (name) VALUES (?)" (Only ("alice" :: Text))
            rows <- query provider "SELECT name FROM users" () :: IO [Only Text]
            map fromOnly rows @?= ["alice"]
    ]

----------------------------------------------------------------------
-- Full integration test (parameterized)
----------------------------------------------------------------------

testFullIntegrationWith :: WithTestDB -> TestTree
testFullIntegrationWith withDB = testGroup "Full integration"
    [ testCase "create, insert, query, update, delete, migrate" $ withDB $ \provider -> do
        execute provider "CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT NOT NULL, email TEXT)" ()
        execute provider "CREATE TABLE posts (id INTEGER PRIMARY KEY, title TEXT NOT NULL, author_id INTEGER, FOREIGN KEY (author_id) REFERENCES users(id))" ()

        execute provider "INSERT INTO users (name, email) VALUES (?, ?)" ("Alice" :: Text, "alice@test.com" :: Text)
        execute provider "INSERT INTO users (name, email) VALUES (?, ?)" ("Bob" :: Text, "bob@test.com" :: Text)
        execute provider "INSERT INTO posts (title, author_id) VALUES (?, ?)" ("Hello World" :: Text, 1 :: Int)
        execute provider "INSERT INTO posts (title, author_id) VALUES (?, ?)" ("Goodbye" :: Text, 2 :: Int)

        rows <- query provider "SELECT p.title, u.name FROM posts p JOIN users u ON p.author_id = u.id ORDER BY p.id" ()
            :: IO [(Text, Text)]
        rows @?= [("Hello World", "Alice"), ("Goodbye", "Bob")]

        n <- execute provider "UPDATE posts SET title = ? WHERE id = ?" ("Hi World" :: Text, 1 :: Int)
        n @?= 1

        rows' <- query provider "SELECT title FROM posts WHERE id = ?" (Only (1 :: Int)) :: IO [Only Text]
        map fromOnly rows' @?= ["Hi World"]

        n' <- execute provider "DELETE FROM posts WHERE id = ?" (Only (2 :: Int))
        n' @?= 1
        count <- query provider "SELECT COUNT(*) FROM posts" () :: IO [Only Int]
        map fromOnly count @?= [1]

        withTransaction provider $ \db' -> do
            execute db' "INSERT INTO posts (title, author_id) VALUES (?, ?)" ("Transactional" :: Text, 1 :: Int)
        count' <- query provider "SELECT COUNT(*) FROM posts" () :: IO [Only Int]
        map fromOnly count' @?= [2]

        (withTransaction provider (\db' -> do
            execute db' "INSERT INTO posts (title, author_id) VALUES (?, ?)" ("Doomed" :: Text, 1 :: Int)
            error "force rollback") :: IO ()) `catch` (\(_ :: SomeException) -> pure ())
        count'' <- query provider "SELECT COUNT(*) FROM posts" () :: IO [Only Int]
        map fromOnly count'' @?= [2]
    ]

----------------------------------------------------------------------
-- Typeclass roundtrip tests (FromField / ToField) — pure, no DB
----------------------------------------------------------------------

testTypeclassRoundtrip :: TestTree
testTypeclassRoundtrip = testGroup "Typeclass roundtrip"
    [ testCase "Int roundtrips through SqlValue" $
        fromField (toField (42 :: Int)) @?= Right (42 :: Int)
    , testCase "Text roundtrips through SqlValue" $
        fromField (toField ("hello" :: Text)) @?= Right ("hello" :: Text)
    , testCase "Bool roundtrips through SqlValue" $
        fromField (toField True) @?= Right True
    , testCase "Maybe Nothing roundtrips as SqlNull" $ do
        case toField (Nothing :: Maybe Int) of
            SqlNull -> pure ()
            other -> assertFailure $ "expected SqlNull, got " ++ show other
        fromField SqlNull @?= Right (Nothing :: Maybe Int)
    , testCase "Maybe Just roundtrips" $
        fromField (toField (Just 7 :: Maybe Int)) @?= Right (Just (7 :: Int))
    , testCase "String roundtrips through SqlValue" $
        fromField (toField ("abc" :: String)) @?= Right ("abc" :: String)
    ]

----------------------------------------------------------------------
-- Per-backend test groups
----------------------------------------------------------------------

#ifdef MYSQL_ENABLED
testGroupMySQL :: TestTree
testGroupMySQL = testGroup "MySQL"
    [ testCRUDWith withTestDBMy
    , testTransactionsWith withTestDBMy
    , testMigrationsWith withTestDBMy
    , testFullIntegrationWith withTestDBMy
    ]
#endif

#ifdef POSTGRES_ENABLED
testGroupPostgres :: TestTree
testGroupPostgres = testGroup "PostgreSQL"
    [ testCRUDWith withTestDBPg
    , testTransactionsWith withTestDBPg
    , testMigrationsWith withTestDBPg
    , testFullIntegrationWith withTestDBPg
    ]
#endif

----------------------------------------------------------------------
-- Test tree
----------------------------------------------------------------------

tests :: TestTree
tests = testGroup "DB"
    [ testTypeclassRoundtrip
#ifdef SQLITE_ENABLED
    , testCRUDWith withTestDBSqlite
    , testTransactionsWith withTestDBSqlite
    , testMigrationsWith withTestDBSqlite
    , testFullIntegrationWith withTestDBSqlite
#endif
#ifdef MYSQL_ENABLED
    , testGroupMySQL
#endif
#ifdef POSTGRES_ENABLED
    , testGroupPostgres
#endif
    ]
