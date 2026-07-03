{-# LANGUAGE ScopedTypeVariables #-}
-- | Transaction support with auto-commit/rollback.
-- Pattern matches Laravel's DB::transaction().
module Lurk.DB.Transaction
    ( withTransaction
    ) where

import Control.Exception (SomeException, catch, throwIO)
import Lurk.DB.Core (DatabaseProvider(..), Query(..))

-- | Run a block inside a transaction. Auto-commit on success, auto-rollback on exception.
--
-- Acquires a single connection from the pool via 'withConnection', so all operations
-- within the transaction run on the same connection.
--
-- @
-- withTransaction provider $ \conn -> do
--     execute conn "INSERT INTO posts (title) VALUES (?)" (Only "Hello")
--     -- If this throws, the INSERT is rolled back
-- @
withTransaction :: (DatabaseProvider db, DatabaseProvider (Conn db)) => db -> (Conn db -> IO a) -> IO a
withTransaction db action = withConnection db $ \conn -> do
    execute conn (Query "BEGIN TRANSACTION") ()
    result <- action conn `catch` (\(e :: SomeException) -> do
        execute conn (Query "ROLLBACK") ()
        throwIO e)
    execute conn (Query "COMMIT") ()
    pure result
