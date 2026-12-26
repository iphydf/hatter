{-# LANGUAGE ForeignFunctionInterface #-}
{-# LANGUAGE ImportQualifiedPost #-}
-- | Secure key-value storage for mobile platforms.
--
-- Provides a callback-based API for writing, reading, and deleting
-- key-value pairs in platform-secure storage (Android SharedPreferences,
-- iOS/watchOS Keychain).  On desktop (no platform bridge registered)
-- an in-memory C stub provides basic functionality so that @cabal test@
-- exercises write/read round-trips without native code.
--
-- Results come back as for the other platform requests, by number
-- ("Hatter.Requests").
module Hatter.SecureStorage
  ( SecureStorageStatus(..)
  , SecureStorageState
  , storageStatusFromInt
  , secureStorageWrite
  , secureStorageRead
  , secureStorageDelete
  , dispatchSecureStorageResult
  )
where

import Data.Text (Text)
import Foreign.C.String (CString)
import Foreign.C.Types (CInt(..))
import Foreign.Ptr (Ptr)
import Hatter.Marshal (withText)
import Hatter.Requests (Requests, answer, request)

-- | Result of a secure storage operation.
data SecureStorageStatus
  = StorageSuccess
  | StorageNotFound
  | StorageError
  deriving (Show, Eq, Ord, Enum, Bounded)

-- | The requests to secure storage. We only get a value if we read one.
type SecureStorageState = Requests (SecureStorageStatus, Maybe Text)

-- | Convert a C bridge status code to 'SecureStorageStatus'.
-- Returns 'Nothing' for unknown codes.
storageStatusFromInt :: CInt -> Maybe SecureStorageStatus
storageStatusFromInt 0 = Just StorageSuccess
storageStatusFromInt 1 = Just StorageNotFound
storageStatusFromInt 2 = Just StorageError
storageStatusFromInt _ = Nothing

-- | Write a key-value pair to secure storage.  Registers @callback@ and
-- calls the C bridge.  The callback fires when the platform responds
-- (or synchronously on desktop via the in-memory stub).
secureStorageWrite :: SecureStorageState -> Text -> Text -> (SecureStorageStatus -> IO ()) -> IO ()
secureStorageWrite storageState key value callback =
  request storageState (callback . fst) $ \ctx requestId ->
    withText key $ \cKey ->
      withText value $ \cValue ->
        c_secureStorageWrite ctx requestId cKey cValue

-- | Read a value from secure storage by key.  Registers @callback@ and
-- calls the C bridge.  The callback receives the status and an optional
-- value ('Just' on success, 'Nothing' on not-found or error).
secureStorageRead :: SecureStorageState -> Text -> (SecureStorageStatus -> Maybe Text -> IO ()) -> IO ()
secureStorageRead storageState key callback =
  request storageState (uncurry callback) $ \ctx requestId ->
    withText key $ \cKey ->
      c_secureStorageRead ctx requestId cKey

-- | Delete a key from secure storage.  Registers @callback@ and calls
-- the C bridge.  The callback fires when the platform responds.
secureStorageDelete :: SecureStorageState -> Text -> (SecureStorageStatus -> IO ()) -> IO ()
secureStorageDelete storageState key callback =
  request storageState (callback . fst) $ \ctx requestId ->
    withText key $ \cKey ->
      c_secureStorageDelete ctx requestId cKey

-- | Dispatch a secure storage result from the platform back to the
-- registered Haskell callback, which is then forgotten.
-- Unknown request IDs or status codes are logged.
dispatchSecureStorageResult :: SecureStorageState -> CInt -> CInt -> Maybe Text -> IO ()
dispatchSecureStorageResult storageState requestId statusCode maybeValue =
  answer "dispatchSecureStorageResult" storageState requestId statusCode
    ((, maybeValue) <$> storageStatusFromInt statusCode)

-- | FFI import: write a key-value pair via the C bridge.
foreign import ccall "secure_storage_write"
  c_secureStorageWrite :: Ptr () -> CInt -> CString -> CString -> IO ()

-- | FFI import: read a value via the C bridge.
foreign import ccall "secure_storage_read"
  c_secureStorageRead :: Ptr () -> CInt -> CString -> IO ()

-- | FFI import: delete a key via the C bridge.
foreign import ccall "secure_storage_delete"
  c_secureStorageDelete :: Ptr () -> CInt -> CString -> IO ()
