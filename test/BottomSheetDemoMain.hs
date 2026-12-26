{-# LANGUAGE OverloadedStrings #-}
-- | Mobile entry point for the bottom-sheet-demo test app.
--
-- Used by the emulator and simulator bottom sheet integration tests.
-- Starts directly in bottom-sheet-demo mode so no runtime switching is needed.
module Main where

import Data.IORef (newIORef, readIORef, writeIORef)
import Data.Text (pack)
import Foreign.Ptr (Ptr)
import Hatter
  ( MobileApp(..)
  , UserState(..)
  , Action
  , startMobileApp
  , platformLog
  , loggingMobileContext
  , newActionState
  , runActionM
  , createAction
  , createOnChange
  , OnChange
  )
import Hatter.AppContext (AppContext(..), derefAppContext)
import Hatter.BottomSheet (BottomSheetAction(..), BottomSheetConfig(..), BottomSheetState, showBottomSheet)
import Hatter.Widget (InputType(..), TextConfig(..), TextInputConfig(..), Widget(..), column, button)

main :: IO (Ptr AppContext)
main = do
  actionState <- newActionState
  bssRef <- newIORef (Nothing :: Maybe BottomSheetState)
  editing <- newIORef False
  onShowActions <- runActionM actionState $
    createAction $ do
      Just bottomSheetState <- readIORef bssRef
      showBottomSheet bottomSheetState
        BottomSheetConfig
          { bscTitle = "Choose Action"
          , bscItems = ["Edit", "Delete", "Share"]
          }
        (\action -> do
          platformLog ("BottomSheet result: " <> pack (show action))
          writeIORef editing (action == BottomSheetItemSelected 0))
  onText <- runActionM actionState $ createOnChange (const (pure ()))
  ctxPtr <- startMobileApp MobileApp
    { maContext     = loggingMobileContext
    , maView        = \_userState -> bottomSheetDemoView onShowActions onText <$> readIORef editing
    , maActionState = actionState
    }
  appCtx <- derefAppContext ctxPtr
  writeIORef bssRef (Just (userBottomSheetState (acUserState appCtx)))
  platformLog "BottomSheet demo app registered"
  pure ctxPtr

-- | Builds a Column with a label and a "Show Actions" button. After "Edit", there's
-- also a field with the focus.
bottomSheetDemoView :: Action -> OnChange -> Bool -> Widget
bottomSheetDemoView onShowActions onText editing = column $
  [ Text TextConfig { tcLabel = "BottomSheet Demo", tcFontConfig = Nothing, tcTextColor = Nothing }
  , button "Show Actions" onShowActions
  ] ++
  [ TextInput TextInputConfig
      { tiInputType  = InputText
      , tiLabel      = "Name"
      , tiHint       = ""
      , tiValue      = ""
      , tiOnChange   = onText
      , tiFontConfig = Nothing
      , tiTextColor  = Nothing
      , tiAutoFocus  = True
      }
  | editing ]
