{-# LANGUAGE OverloadedStrings #-}
-- | Mobile entry point for the layout-demo test app.
--
-- Used by the emulator integration tests. The app shows the screens of all
-- layout cases at once.
module Main where

import Foreign.Ptr (Ptr)
import Hatter (startMobileApp, platformLog, loggingMobileContext, MobileApp(..), newActionState)
import Hatter.AppContext (AppContext)
import Hatter.LayoutCases (layoutCases)
import Hatter.Widget (column, row)

main :: IO (Ptr AppContext)
main = do
  platformLog "Layout demo app registered"
  actionState <- newActionState
  let (left, right) = splitAt 4 (map snd layoutCases)
  startMobileApp MobileApp
    { maContext     = loggingMobileContext
    , maView        = \_userState -> pure (row [column left, column right])
    , maActionState = actionState
    }
