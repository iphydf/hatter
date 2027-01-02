{-# LANGUAGE ForeignFunctionInterface #-}
{-# LANGUAGE ImportQualifiedPost #-}
{-# LANGUAGE OverloadedStrings #-}
-- | Native platform sign-in API for mobile platforms.
--
-- Provides a callback-based API for starting sign-in flows using
-- platform-native identity providers:
--
--   * iOS\/watchOS: Sign in with Apple (@ASAuthorizationAppleIDProvider@)
--   * Android\/Wear OS: Google identity via @AccountManager@
--   * Desktop: stub returns fake credentials synchronously
--
-- Results come back by request number, as for the other platform
-- requests ("Hatter.Requests").
module Hatter.PlatformSignIn
  ( SignInProvider(..)
  , SignInCredential(..)
  , SignInResult(..)
  , PlatformSignInState
  , providerToInt
  , providerFromInt
  , signInResultFromInt
  , startPlatformSignIn
  , dispatchPlatformSignInResult
  )
where

import Data.Text (Text)
import Foreign.C.Types (CInt(..))
import Foreign.Ptr (Ptr)
import Hatter.Requests (Requests, answer, request)

-- | Identity provider for platform sign-in.
data SignInProvider
  = AppleSignIn   -- ^ Sign in with Apple (iOS\/watchOS)
  | GoogleSignIn  -- ^ Google identity (Android\/Wear OS)
  deriving (Show, Eq)

-- | Credentials returned by a successful platform sign-in.
data SignInCredential = SignInCredential
  { sicIdentityToken :: Maybe Text
    -- ^ JWT (Apple) or OAuth2 access token (Google)
  , sicUserId        :: Text
    -- ^ Stable user ID from the provider
  , sicEmail         :: Maybe Text
    -- ^ Email address (may be relay address for Apple)
  , sicFullName      :: Maybe Text
    -- ^ Full name if provided by the user
  , sicProvider      :: SignInProvider
    -- ^ Which provider issued these credentials
  }
  deriving (Show, Eq)

-- | Result of a platform sign-in attempt.
data SignInResult
  = SignInSuccess SignInCredential  -- ^ Successful sign-in with credentials
  | SignInCancelled                 -- ^ User cancelled the sign-in
  | SignInError Text                -- ^ Platform-specific error message
  deriving (Show, Eq)

-- | What waits for the platform's sign-in requests.
type PlatformSignInState = Requests SignInResult

-- | Convert a 'SignInProvider' to its C bridge integer code.
providerToInt :: SignInProvider -> CInt
providerToInt AppleSignIn  = 0
providerToInt GoogleSignIn = 1

-- | Convert a C bridge integer code to a 'SignInProvider'.
-- Returns 'Nothing' for unknown codes.
providerFromInt :: CInt -> Maybe SignInProvider
providerFromInt 0 = Just AppleSignIn
providerFromInt 1 = Just GoogleSignIn
providerFromInt _ = Nothing

-- | Convert C bridge status code and credential fields to 'SignInResult'.
-- Returns 'Nothing' for unknown status codes.
signInResultFromInt :: CInt -> Maybe Text -> Maybe Text -> Maybe Text -> Maybe Text -> CInt -> Maybe SignInResult
signInResultFromInt 0 maybeToken (Just userId) maybeEmail maybeFullName providerCode =
  case providerFromInt providerCode of
    Just provider -> Just $ SignInSuccess SignInCredential
      { sicIdentityToken = maybeToken
      , sicUserId        = userId
      , sicEmail         = maybeEmail
      , sicFullName      = maybeFullName
      , sicProvider      = provider
      }
    Nothing -> Nothing
signInResultFromInt 0 _ Nothing _ _ _ = Nothing
signInResultFromInt 1 _ _ _ _ _ = Just SignInCancelled
signInResultFromInt 2 _ _ _ (Just errorMsg) _ = Just (SignInError errorMsg)
signInResultFromInt 2 _ _ _ Nothing _ = Just (SignInError "")
signInResultFromInt _ _ _ _ _ _ = Nothing

-- | Start a platform sign-in flow. Registers @callback@ and calls
-- the C bridge. The callback fires when the sign-in completes
-- (or synchronously on desktop via the stub that returns fake credentials).
startPlatformSignIn :: PlatformSignInState -> SignInProvider -> (SignInResult -> IO ()) -> IO ()
startPlatformSignIn signInState provider callback =
  request signInState callback $ \ctx requestId ->
    c_platformSignInStart ctx requestId (providerToInt provider)

-- | Dispatch a platform sign-in result from the platform back to the
-- registered Haskell callback. Removes the callback after firing.
-- Unknown request IDs or status codes are logged.
dispatchPlatformSignInResult :: PlatformSignInState -> CInt -> CInt -> Maybe Text -> Maybe Text -> Maybe Text -> Maybe Text -> CInt -> IO ()
dispatchPlatformSignInResult signInState requestId statusCode maybeToken maybeUserId maybeEmail maybeFullName providerCode =
  answer "dispatchPlatformSignInResult" signInState requestId statusCode
    (signInResultFromInt statusCode maybeToken maybeUserId maybeEmail maybeFullName providerCode)

-- | FFI import: start a platform sign-in via the C bridge.
foreign import ccall "platform_sign_in_start"
  c_platformSignInStart :: Ptr () -> CInt -> CInt -> IO ()
