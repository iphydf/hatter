{-# LANGUAGE ImportQualifiedPost #-}
{-# LANGUAGE OverloadedStrings   #-}
-- | A Hatter app for trying the browser platform: a counter with round
-- corners that a tap sets back to 0, the page's width, the last 3
-- lifecycle events, the language, a text field, and a list kept at
-- its end as notes come in. The notes and the note being written are kept in
-- the app's files, so they are there again after a reload. A button deletes
-- the notes if the user says yes in a dialog.
module Main (main) where

import Control.Exception (IOException, try)
import Control.Monad (when)
import Data.ByteString qualified as BS
import Data.IORef (modifyIORef', newIORef, readIORef, writeIORef)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text
import Hatter (LifecycleEvent (..), MobileApp (..), MobileContext (..), SystemColors (..), SystemStyle (..), UserState (..), createAction, createOnChange, loggingMobileContext, newActionState, runActionM, systemStyle)
import Hatter.DeviceInfo (DeviceInfo (..), getDeviceInfo)
import Hatter.Dialog (DialogAction (..), DialogConfig (..), showDialog)
import Hatter.Browser (runBrowser)
import Hatter.FilesDir (getAppFilesDir)
import Hatter.Locale (getSystemLocale)
import Hatter.Widget

foreign export javascript "start" start :: IO ()

start :: IO ()
start = runBrowser demo

-- | The page starts the app with 'start'.
main :: IO ()
main = pure ()

demo :: IO MobileApp
demo = do
  actions <- newActionState
  count <- newIORef (0 :: Int)
  life <- newIORef []
  dir <- getAppFilesDir
  let kept name = either (const Text.empty) Text.decodeUtf8Lenient
        <$> (try (BS.readFile (dir <> name)) :: IO (Either IOException BS.ByteString))
      keep name = BS.writeFile (dir <> name) . Text.encodeUtf8
  draft <- newIORef =<< kept "/draft"
  notes <- newIORef . Text.lines =<< kept "/notes"
  -- We only have this once Hatter draws the app.
  drawn <- newIORef (Nothing :: Maybe UserState)
  let write note = writeIORef draft note >> keep "/draft" note
      ask state = showDialog (userDialogState state)
        DialogConfig { dcTitle = "Delete the notes?", dcMessage = "You can’t undo this.", dcButton1 = "Yes", dcButton2 = Just "No", dcButton3 = Nothing }
        (\answer -> when (answer == DialogButton1) $ writeIORef notes [] >> keep "/notes" Text.empty)
  (more, less, none, add, clear, typed) <- runActionM actions $ (,,,,,)
    <$> createAction (modifyIORef' count (+ 1))
    <*> createAction (modifyIORef' count (subtract 1))
    <*> createAction (writeIORef count 0)
    <*> createAction (do
          note <- readIORef draft
          modifyIORef' notes (<> [note])
          keep "/notes" . Text.unlines =<< readIORef notes
          write Text.empty)
    <*> createAction (mapM_ ask =<< readIORef drawn)
    <*> createOnChange write
  let view n note written device events language colours = column
        [ Tappable none (Styled defaultStyle { wsPadding = Just 16, wsCorners = Just (rounded 16), wsBackgroundColor = Just (scAccentSoft colours) } (text ("Count: " <> Text.pack (show n))))
        , row [button "+" more, button "-" less]
        , text (Text.pack (show (diScreenWidth device)) <> " wide")
        , text (Text.unwords (map (Text.pack . show) (reverse events)))
        , text language
        , TextInput TextInputConfig
            { tiInputType = InputText
            , tiLabel = ""
            , tiHint = "A note"
            , tiValue = note
            , tiOnChange = typed
            , tiFontConfig = Nothing
            , tiTextColor = Nothing
            , tiAutoFocus = True
            }
        , row [button "Add" add, button "Clear" clear]
        , Styled defaultStyle { wsWeight = Just 1 } $ LazyColumn LazyConfig
            { lcItems = [keyedItem i (Styled defaultStyle { wsPadding = Just 8 } (text line)) | (i, line) <- zip [0 ..] written]
            , lcAtEnd = True
            , lcOnScroll = Nothing
            , lcJump = Jump 0 Nothing
            }
        ]
  pure MobileApp
    { maContext = loggingMobileContext { onLifecycle = \event -> modifyIORef' life (take 3 . (event :)) }
    , maView = \state -> do
        writeIORef drawn (Just state)
        view <$> readIORef count <*> readIORef draft <*> readIORef notes <*> getDeviceInfo <*> readIORef life <*> getSystemLocale <*> (ssColors <$> systemStyle)
    , maActionState = actions
    }
