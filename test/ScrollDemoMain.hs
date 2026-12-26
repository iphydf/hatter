{-# LANGUAGE OverloadedStrings #-}
-- | Mobile entry point for the scroll-demo test app.
--
-- Used by the emulator and simulator ScrollView integration tests.
-- Starts directly in scroll-demo mode so no runtime switching is needed.
module Main where

import Data.Text qualified as Text
import Foreign.Ptr (Ptr)
import Hatter (startMobileApp, platformLog, loggingMobileContext, MobileApp(..), newActionState, runActionM, createAction, Action)
import Hatter.AppContext (AppContext)
import Hatter.Widget (LayoutSettings(..), TextConfig(..), Widget(..), column, item, button)

main :: IO (Ptr AppContext)
main = do
  platformLog "Scroll demo app registered"
  actionState <- newActionState
  view <- runActionM actionState $ scrollDemoView
    <$> createAction (pure ())
    <*> createAction (platformLog "Swiped")
    <*> createAction (platformLog "Bottom swiped")
    <*> createAction (platformLog "Bottom held")
  startMobileApp MobileApp
    { maContext     = loggingMobileContext
    , maView        = \_userState -> pure view
    , maActionState = actionState
    }

-- | Builds a scrollable Column containing 20 text items followed by a button.
-- Users can swipe the column to the right. The button is in a column with its
-- own handlers for a swipe and a long press.
scrollDemoView :: Action -> Action -> Action -> Action -> Widget
scrollDemoView onReachedBottom onSwiped onBottomSwiped onBottomHeld = Column (LayoutSettings
  [ item (Swipeable onSwiped $ column
    ( map (\itemNumber -> Text TextConfig
        { tcLabel = "Item " <> Text.pack (show (itemNumber :: Int)), tcFontConfig = Nothing, tcTextColor = Nothing }) [1..20]
    ++ [Swipeable onBottomSwiped $ LongPressable onBottomHeld $ column [button "Reached Bottom" onReachedBottom]]
    ))
  ] True)
