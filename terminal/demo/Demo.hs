{-# LANGUAGE ImportQualifiedPost #-}
{-# LANGUAGE OverloadedStrings   #-}
-- | A Hatter app for trying the terminal. It has a list of notes and a dialog to
-- delete them. The tests also start it.
module Demo (demo) where

import Control.Monad (when)
import Data.IORef (modifyIORef', newIORef, readIORef, writeIORef)
import Hatter
import Hatter.Dialog (DialogAction (..), DialogConfig (..), showDialog)

demo :: IO MobileApp
demo = do
  actions <- newActionState
  notes <- newIORef []
  draft <- newIORef ""
  -- We only have this once Hatter draws the app.
  user <- newIORef Nothing
  let ask state = showDialog (userDialogState state) (DialogConfig "Delete all notes?" "You can\x2019t undo this." "Delete" (Just "Cancel") Nothing)
        (\answer -> when (answer == DialogButton1) (writeIORef notes []))
  (add, clear, typed) <- runActionM actions $ (,,)
    <$> createAction (readIORef draft >>= \note -> modifyIORef' notes (<> [note]) >> writeIORef draft "")
    <*> createAction (readIORef user >>= mapM_ ask)
    <*> createOnChange (writeIORef draft)
  let view note written = column
        [ Styled defaultStyle { wsWeight = Just 1 } $ LazyColumn LazyConfig
            { lcItems = zipWith (\i -> keyedItem i . text) [0 ..] written, lcAtEnd = True, lcOnScroll = Nothing, lcJump = Jump 0 Nothing }
        , TextInput (TextInputConfig InputText "" "A note" note typed Nothing Nothing True)
        , row [button "Add" add, button "Delete all" clear]
        ]
  pure MobileApp
    { maContext = loggingMobileContext
    , maActionState = actions
    , maView = \state -> writeIORef user (Just state) >> view <$> readIORef draft <*> readIORef notes
    }
