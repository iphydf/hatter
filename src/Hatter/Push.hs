{-# LANGUAGE ImportQualifiedPost #-}
{-# LANGUAGE OverloadedStrings #-}
-- | UnifiedPush: the push apps (distributors) on the device, and
-- registering the app with one under a connection token.
-- 'Hatter.Lifecycle.onPush' gets the push apps' replies with the token, also
-- when a push started the app.
--
-- On iOS, Apple is the only push app. An app needs the @aps-environment@
-- entitlement and the URL of a relay to Apple as @HatterPushRelay@ in
-- @Info.plist@. iOS shows the pushes itself and doesn't start the app for them.
-- Other platforms have no push apps.
--
-- An app on iOS can have a notification service extension, which decrypts pushes
-- and changes their text. The app gives it keys using 'shareWithExtension'.
module Hatter.Push
  ( PushApp(..)
  , PushToken(..)
  , Distributor(..)
  , PushEvent(..)
  , pushDistributors
  , registerPush
  , unregisterPush
  , shareWithExtension
  , sharedWithExtension
  , pushEventFromInt
  ) where

import Control.Monad (forM_)
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.String (IsString)
import Data.Text (Text)
import Data.Text qualified as Text
import Foreign.C.String (CString)
import Foreign.C.Types (CChar, CInt(..))
import Foreign.Ptr (Ptr)
import Hatter.Marshal (takeText, withText)

-- | The package of a push app.
newtype PushApp = PushApp { unPushApp :: Text }
  deriving (Show, Eq)
  deriving newtype IsString

-- | A connection token. The app chooses one for each registration.
newtype PushToken = PushToken { unPushToken :: Text }
  deriving (Show, Eq)
  deriving newtype IsString

-- | A push app and its display name.
data Distributor = Distributor
  { distributorPackage :: PushApp
  , distributorName    :: Text
  } deriving (Show, Eq)

-- | Events a push app sends about a connection token.
data PushEvent
  = NewEndpoint PushToken Text
    -- ^ The URL for the app's server to send pushes to.
  | Pushed PushToken ByteString
    -- ^ A message, encrypted as RFC 8291 says.
  | Unregistered PushToken (Maybe PushApp)
    -- ^ The push app dropped the token, and maybe named a push app to
    -- use instead.
  | RegistrationFailed PushToken Text
    -- ^ The reason given.
  | TemporarilyUnavailable PushToken
  | NotAllowed PushToken
    -- ^ The user doesn't allow notifications. Pushes would be useless.
  deriving (Show, Eq)

foreign import ccall "push_distributors" c_distributors :: IO CString
foreign import ccall "push_register"     c_register     :: CString -> CString -> IO ()
foreign import ccall "push_unregister"   c_unregister   :: CString -> CString -> IO ()
foreign import ccall "push_share"        c_share        :: CString -> Ptr CChar -> CInt -> IO ()
foreign import ccall "push_unshare"      c_unshare      :: CString -> IO ()
foreign import ccall "push_shared"       c_shared       :: IO CString

-- | Get the push apps on the device.
pushDistributors :: IO [Distributor]
pushDistributors = do
  text <- takeText =<< c_distributors
  pure [ Distributor (PushApp package) (Text.drop 1 name)
       | line <- Text.lines text, let (package, name) = Text.breakOn "\t" line, not (Text.null package) ]

-- | Register with a push app under a connection token.
registerPush :: PushApp -> PushToken -> IO ()
registerPush (PushApp app) (PushToken token) = withText app $ \a -> withText token (c_register a)

unregisterPush :: PushApp -> PushToken -> IO ()
unregisterPush (PushApp app) (PushToken token) = withText app $ \a -> withText token (c_unregister a)

-- | Replace all shared values with a name prefix. The extension can read them even
-- if the phone is locked. They are in the Keychain group of the extension. Its
-- bundle ID must be the one of the app with @.push@ at the end. This does nothing
-- on platforms without extensions.
shareWithExtension :: Text -> [(Text, ByteString)] -> IO ()
shareWithExtension prefix values = do
  before <- filter (Text.isPrefixOf prefix) <$> sharedWithExtension
  -- Remove the old values last. A push may arrive in between.
  forM_ values $ \(name, value) ->
    withText name $ \cname -> BS.useAsCStringLen value $ \(bytes, len) -> c_share cname bytes (fromIntegral len)
  forM_ (filter (`notElem` map fst values) before) $ \name -> withText name c_unshare

-- | Get the names of all shared values.
sharedWithExtension :: IO [Text]
sharedWithExtension = Text.lines <$> (takeText =<< c_shared)

-- | Make an event from a PushBridge.h kind and the fields.
pushEventFromInt :: CInt -> PushToken -> Text -> ByteString -> Maybe PushEvent
pushEventFromInt kind token text message = case kind of
  0 -> Just (NewEndpoint token text)
  1 -> Just (Pushed token message)
  2 -> Just (Unregistered token (if Text.null text then Nothing else Just (PushApp text)))
  3 -> Just (RegistrationFailed token text)
  4 -> Just (TemporarilyUnavailable token)
  5 -> Just (NotAllowed token)
  _ -> Nothing
