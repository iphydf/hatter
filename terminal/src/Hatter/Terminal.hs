{-# LANGUAGE ImportQualifiedPost #-}
{-# LANGUAGE LambdaCase          #-}
{-# LANGUAGE OverloadedStrings   #-}
{-# LANGUAGE ScopedTypeVariables #-}
-- | Runs a Hatter app in a terminal: the widgets drawn in character cells,
-- Tab and the arrow keys to move between what can be tapped or typed in,
-- Enter to tap, Esc for Back.
module Hatter.Terminal
  ( TerminalConfig (..)
  , terminalConfig
  , runTerminal
  ) where

import Control.Concurrent (forkIO)
import Control.Concurrent.Chan (newChan, readChan, writeChan)
import Control.Exception (SomeException, bracket, finally, try)
import Control.Monad (forM_, forever, unless, void, when)
import Control.Monad.State.Strict (evalStateT, execStateT)
import Data.Text (Text)
import Data.Text qualified as Text
import GHC.Clock (getMonotonicTime)
import GHC.IO.Handle (hDuplicate, hDuplicateTo)
import Graphics.Vty qualified as Vty
import Graphics.Vty.Platform.Unix (mkVtyWithSettings)
import Graphics.Vty.Platform.Unix.Settings (UnixSettings (..), defaultSettings)
import Hatter (MobileApp)
import Hatter.Lifecycle (LifecycleEvent (..))
import Hatter.Widget (ResourceName)
import System.Directory (XdgDirectory (..), createDirectoryIfMissing, getXdgDirectory)
import System.Environment (lookupEnv)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO (BufferMode (..), Handle, IOMode (..), hSetBuffering, stderr, stdout, withFile)
import System.Posix.Files (ownerReadMode, ownerWriteMode, setFileMode, unionFileModes)
import System.Posix.IO (FdOption (..), dup, setFdOption, stdOutput)
import System.Posix.Signals (Handler (..), installHandler, sigHUP, sigTERM)
import System.Posix.Types (Fd)
import System.Process (readProcessWithExitCode)

import Hatter.Terminal.Draw
import Hatter.Terminal.Events
import Hatter.Terminal.Layout
import Hatter.Terminal.Platform

data TerminalConfig = TerminalConfig
  { terminalName  :: String
    -- ^ Names the app's directories.
  , terminalGlyph :: ResourceName -> Maybe Text
    -- ^ What to show for the app's image resources, like its icons.
  }

terminalConfig :: String -> TerminalConfig
terminalConfig name = TerminalConfig name (const Nothing)

-- | Keeps the app's files in the XDG data directory, its database key in
-- a file there only the user can read, and its log there too. The app is
-- made once those are set up.
runTerminal :: TerminalConfig -> IO MobileApp -> IO ()
runTerminal config makeApp = do
  dir <- getXdgDirectory XdgData (terminalName config)
  createDirectoryIfMissing True dir
  screen <- dup stdOutput
  setFdOption screen CloseOnExec True
  logged (dir </> "log.txt") $ do
    setFilesDir dir
    setDeviceName
    keepKeyIn (dir </> "database.key")
    settings <- Settings <$> darkTerminal <*> clock24
    events <- newChan
    install settings (writeChan events . Right)
    -- A second signal ends the program immediately.
    forM_ [sigHUP, sigTERM] $ \signal -> installHandler signal (CatchOnce (writeChan events (Right Quit))) Nothing
    modernWidths
    bracket (openScreen screen) Vty.shutdown $ \vty -> do
      let out = Vty.outputIface vty
          colours = coloursFor (settingDark settings) (Vty.outputColorMode out)
      (width, height) <- Vty.displayBounds out
      setScreenWidth (widthOfColumns width)
      st <- begin (terminalGlyph config) colours (Two width height) =<< makeApp
      pictures <- newPictures
      void (forkIO (forever (writeChan events . Left =<< Vty.nextEvent vty)))
      let loop now began = unless (stEnded now) $ do
            image <- paint colours pictures (stSize now) (frameOps (stFrame now))
            Vty.update vty (Vty.picForImage image)
              { Vty.picCursor = maybe Vty.NoCursor (uncurry Vty.AbsoluteCursor) (frameCursor (stFrame now)) }
            ended <- getMonotonicTime
            when (ended - began >= 0.1) (logLine ("slow: " <> Text.pack (show (round ((ended - began) * 1000) :: Int)) <> " ms"))
            event <- readChan events
            case event of
              Left (Vty.EvKey (Vty.KChar 'l') [Vty.MCtrl]) -> Vty.refresh vty
              Right (Notify True _ _)                      -> Vty.ringTerminalBell out
              _                                            -> pure ()
            next <- getMonotonicTime
            execStateT (either handle answer event) now >>= (`loop` next)
      (getMonotonicTime >>= loop st) `finally` evalStateT (lifecycle [Pause, Stop, Destroy]) st

-- | Open the terminal and turn on mouse events and bracketed pastes.
openScreen :: Fd -> IO Vty.Vty
openScreen screen = do
  settings <- defaultSettings
  vty <- mkVtyWithSettings Vty.defaultConfig settings { settingOutputFd = screen }
  let out = Vty.outputIface vty
  Vty.setMode out Vty.Mouse True
  -- Don't report moves while a button is held, because vty turns each
  -- of them into another press.
  when (Vty.supportsMode out Vty.Mouse) (Vty.outputByteBuffer out "\ESC[?1002l\ESC[?1000h")
  Vty.setMode out Vty.BracketedPaste True
  pure vty

-- | Redirect stdout and stderr to a file while an action runs, because output
-- would break the screen. Only the user may read the file. It has parts of the
-- text on the screen.
logged :: FilePath -> IO a -> IO a
logged path act = withFile path AppendMode $ \file -> do
  setFileMode path (ownerReadMode `unionFileModes` ownerWriteMode)
  let into :: Handle -> IO b -> IO b
      into handle' = bracket (hDuplicate handle' <* hDuplicateTo file handle' <* hSetBuffering handle' LineBuffering)
                             (`hDuplicateTo` handle') . const
  into stdout (into stderr act)

-- | Dark unless the terminal says its background is light.
darkTerminal :: IO Bool
darkTerminal = lookupEnv "COLORFGBG" >>= \case
  Just colours | [(n, "")] <- reads (reverse (takeWhile (/= ';') (reverse colours))) ->
    pure (n < 7 || n == (8 :: Int))
  _ -> pure True

-- | As the locale writes times: 12 hours if it has AM and PM.
clock24 :: IO Bool
clock24 = try (readProcessWithExitCode "locale" ["t_fmt"] "") >>= \case
  Right (ExitSuccess, out, _) -> pure (not (any (`Text.isInfixOf` Text.pack out) ["%r", "%I", "%l", "%p"]))
  Right _ -> pure True
  Left (_ :: SomeException) -> pure True
