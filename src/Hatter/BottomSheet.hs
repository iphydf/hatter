{-# LANGUAGE ForeignFunctionInterface #-}
{-# LANGUAGE ImportQualifiedPost #-}
{-# LANGUAGE OverloadedStrings #-}
-- | Bottom sheet / action menu API for mobile platforms.
--
-- Provides an imperative API for showing platform-native bottom sheets
-- (Android BottomSheetDialog, iOS UISheetPresentationController,
-- watchOS .confirmationDialog).
-- Bottom sheets are fire-and-forget: the platform manages the sheet lifecycle
-- independently of the Haskell UI rendering loop.
--
-- Results come back by request number, as for the other platform
-- requests ("Hatter.Requests").
module Hatter.BottomSheet
  ( BottomSheetAction(..)
  , BottomSheetConfig(..)
  , BottomSheetState
  , bottomSheetActionFromInt
  , showBottomSheet
  , dispatchBottomSheetResult
  )
where

import Data.Int (Int32)
import Data.Text (Text)
import Data.Text qualified as Text
import Foreign.C.String (CString)
import Foreign.C.Types (CInt(..))
import Foreign.Ptr (Ptr)
import Hatter.Marshal (withText)
import Hatter.Requests (Requests, answer, request)
import Unwitch.Convert.CInt qualified as CInt

-- | Result of a bottom sheet interaction.
data BottomSheetAction
  = BottomSheetItemSelected Int32  -- ^ 0-based index of the selected item
  | BottomSheetDismissed           -- ^ The user dismissed the sheet without selecting
  deriving (Show, Eq)

-- | Configuration for a bottom sheet.
data BottomSheetConfig = BottomSheetConfig
  { bscTitle :: Text       -- ^ Sheet title
  , bscItems :: [Text]     -- ^ Selectable item labels, each on one line
  }

-- | What waits for the platform's bottom sheet requests.
type BottomSheetState = Requests BottomSheetAction

-- | Convert a C bridge action code to 'BottomSheetAction'.
-- @-1@ is dismissed, @>= 0@ is item index.
-- Returns 'Nothing' for codes @< -1@.
bottomSheetActionFromInt :: CInt -> Maybe BottomSheetAction
bottomSheetActionFromInt (-1) = Just BottomSheetDismissed
bottomSheetActionFromInt code
  | code >= 0 = Just (BottomSheetItemSelected (CInt.toInt32 code))
  | otherwise = Nothing

-- | Show a bottom sheet with the given configuration.  Registers
-- @callback@ and calls the C bridge.  The callback fires when the
-- user taps an item or dismisses the sheet (or synchronously on
-- desktop via the stub that auto-selects the first item).
showBottomSheet :: BottomSheetState -> BottomSheetConfig -> (BottomSheetAction -> IO ()) -> IO ()
showBottomSheet bottomSheetState config callback =
  request bottomSheetState callback $ \ctx requestId ->
    withText (bscTitle config) $ \cTitle ->
      withText joinedItems $ \cItems ->
        c_bottomSheetShow ctx requestId cTitle cItems
  where
    -- The platforms split the items at newlines.
    joinedItems = Text.intercalate "\n" (map (Text.replace "\n" " ") (bscItems config))

-- | Dispatch a bottom sheet result from the platform back to the
-- registered Haskell callback.  Removes the callback after firing.
-- Unknown request IDs or action codes are logged.
dispatchBottomSheetResult :: BottomSheetState -> CInt -> CInt -> IO ()
dispatchBottomSheetResult bottomSheetState requestId actionCode =
  answer "dispatchBottomSheetResult" bottomSheetState requestId actionCode
    (bottomSheetActionFromInt actionCode)

-- | FFI import: show a bottom sheet via the C bridge.
foreign import ccall "bottom_sheet_show"
  c_bottomSheetShow :: Ptr () -> CInt -> CString -> CString -> IO ()
