{-# LANGUAGE ImportQualifiedPost #-}
{-# LANGUAGE LambdaCase          #-}
{-# LANGUAGE OverloadedStrings   #-}
module Main (main) where

import Codec.Compression.Zlib qualified as Zlib
import Codec.Picture (Pixel8, PixelRGB8 (..), encodeBitmap, encodeGifImage, encodeJpeg, encodePng, generateImage,
                      imageHeight, imageWidth)
import Codec.Picture.Png.Internal.Type (PngIHdr (..), PngImageType (..), PngInterlaceMethod (..), PngRawImage (..),
                                        iDATSignature, iENDSignature, mkRawChunk)
import Codec.Picture.Types (convertImage)
import Control.Exception (IOException, bracket_, try)
import Control.Monad (foldM, forM_, join, unless, when)
import Control.Monad.State.Strict (execStateT)
import Data.Binary (encode)
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.ByteString.Lazy qualified as LBS
import Data.Foldable (toList)
import Data.IORef (modifyIORef', newIORef, readIORef, writeIORef)
import Data.IntMap.Strict qualified as IntMap
import Data.Maybe (isNothing)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text
import Data.Text.Lazy qualified as LazyText
import Demo (demo)
import GHC.IO.Encoding (getFileSystemEncoding, getForeignEncoding, mkTextEncoding, setFileSystemEncoding,
                        setForeignEncoding)
import Graphics.Vty qualified as Vty
import Graphics.Vty.PictureToSpans (displayOpsForPic)
import Graphics.Vty.Span (SpanOp (..))
import Hatter (MobileApp (..), MobileContext (..), UserState (..), createAction, createOnChange, createOnScroll, loggingMobileContext,
               newActionState, runActionM, saveFile)
import Hatter.Action (Action (..), OnChange (..), OnScroll)
import Hatter.BottomSheet (BottomSheetConfig (..), showBottomSheet)
import Hatter.DatabaseKey (DatabaseKey (..), databaseKey)
import Hatter.DeviceInfo (diScreenWidth, getDeviceInfo)
import Hatter.Dialog (DialogConfig (..), showDialog)
import Hatter.FilesDir (getAppFilesDir)
import Hatter.LayoutCases (layoutCases)
import Hatter.Notification (Notification (..), NotificationKind (..), setServiceStatus, showNotification, updateNotification)
import Hatter.Permission (Permission (..), requestPermission)
import Hatter.SecureStorage (secureStorageWrite)
import Hatter.Terminal (runTerminal, terminalConfig)
import Hatter.Terminal.Draw (Colours (..), coloursFor, newPictures, paint)
import Hatter.Terminal.Events (St (..), answer, begin, handle)
import Hatter.Terminal.Layout
import Hatter.Terminal.Picture (decode, pictureSize, readPicture)
import Hatter.Terminal.Platform (Settings (..), install, keepKeyIn, modernWidths, setFilesDir)
import Hatter.Widget
import System.Directory (doesFileExist)
import System.Environment (setEnv)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO (Handle, hFlush)
import System.IO.Temp (withSystemTempDirectory)
import System.Posix.Files (fileMode, getFileStatus)
import System.Posix.IO (closeFd, dupTo, fdToHandle, stdError, stdInput, stdOutput)
import System.Posix.Process (ProcessStatus (..), forkProcess, getProcessStatus)
import System.Posix.Signals (sigKILL, sigTERM, signalProcess)
import System.Posix.Terminal (openPseudoTerminal)
import System.Posix.Types (ProcessID)
import System.Process (callCommand)
import System.Timeout (timeout)
import Test.Tasty
import Test.Tasty.HUnit

main :: IO ()
main = do
  modernWidths
  -- Run the apps before the tests start other threads. If one of those holds a
  -- lock, the forked process can never take it.
  apps <- appTests
  defaultMain $ testGroup "terminal" [layoutTests, drawTests, pictureTests, filesTests, eventTests, apps]

-- | The test suite's heap is capped, so a picture decoded whole fails them.
pictureTests :: TestTree
pictureTests = testGroup "pictures"
  -- 4937 bytes saying they are 100000 by 100000 pixels, as a friend may send.
  [ testCase "reads a picture's size without decoding it" $
      pictureSize "test/bomb.png" >>= (@?= Just (100000, 100000))
  , testCase "doesn't decode what could take all the memory" $ do
      many <- BS.readFile "test/bomb.png"
      let zeros = Zlib.compressWith Zlib.defaultCompressParams { Zlib.compressLevel = Zlib.bestSpeed } (LBS.replicate 400000001 0)
          long = PngRawImage (PngIHdr 1 1 8 PngGreyscale 0 0 PngNoInterlace) [mkRawChunk iDATSignature zeros, mkRawChunk iENDSignature ""]
      forM_ [ ("many pixels", many)
            , ("more data than pixels", LBS.toStrict (encode long))
            , ("a large picture on a small screen", "GIF89a\1\0\1\0\0\0\0,\0\0\0\0\xff\xff\xff\xff\0\2\2L\1\0;")
            , ("a second frame", "\xff\xd8\xff\xc2\0\x0b\8\0\1\0\1\1\1\x11\0\xff\xc3\0\x0b\8\xff\xff\xff\xff\1\1\x11\0\xff\xd9")
            ] $ \(name, bytes) ->
        decode bytes >>= assertEqual name Nothing . fmap imageWidth
  , testCase "reads PNGs, JPEGs, GIFs and BMPs" $ withSystemTempDirectory "pictures" $ \dir ->
      forM_ [ encodePng colours, encodeJpeg (convertImage colours), encodeGifImage (generateImage (\_ _ -> 0 :: Pixel8) 30 20)
            , encodeBitmap colours ] $ \bytes -> do
        LBS.writeFile (dir </> "picture") bytes
        pictureSize (dir </> "picture") >>= (@?= Just (30, 20))
        readPicture (dir </> "picture") >>= (@?= Just (30, 20)) . fmap (\image -> (imageWidth image, imageHeight image))
  ]
  where colours = generateImage (\x y -> PixelRGB8 (fromIntegral x) (fromIntegral y) 0) 30 20

filesTests :: TestTree
filesTests = testGroup "files"
  [ testCase "keeps its files where it's told in the C locale too" $ do
      -- What the environment gives there for "/tmp/café".
      let dir = "/tmp/caf\56515\56489"
      (setFilesDir dir >> getAppFilesDir) `inCLocale` (@?= dir)
  , testCase "can't use a damaged database key, but asks for it again" $ withSystemTempDirectory "key" $ \dir -> do
      let path = dir </> "database.key"
      keepKeyIn path
      databaseKey >>= \made -> BS.readFile path >>= (made @?=) . DatabaseKey
      key <- BS.readFile path
      BS.writeFile path "short"
      databaseKey >>= (@?= KeyStoreFailed)
      BS.writeFile path key
      databaseKey >>= (@?= DatabaseKey key)
  ]
  where
    -- GHC's encodings in the C locale: what it can't encode, C's strings
    -- leave out, and its paths keep as the bytes they were.
    inCLocale action check = do
      ascii <- mkTextEncoding "ASCII//IGNORE"
      roundtrip <- mkTextEncoding "ASCII//ROUNDTRIP"
      (strings, paths) <- (,) <$> getForeignEncoding <*> getFileSystemEncoding
      check =<< bracket_ (setForeignEncoding ascii >> setFileSystemEncoding roundtrip)
                         (setForeignEncoding strings >> setFileSystemEncoding paths) action

layoutTests :: TestTree
layoutTests = testGroup "layout"
  [ testCase "wraps text at spaces" $
      map snd (breakLines 10 "the quick brown fox jumps") @?= ["the quick", "brown fox", "jumps"]
  , testCase "keeps a word that ends the line on it" $
      map snd (breakLines 9 "the quick brown") @?= ["the quick", "brown"]
  , testCase "puts the cursor after a wrapped space" $
      cursorAt (breakLines 10 "the quick brown") 10 @?= (1, 0)
  , testGroup "follows the rules" $ flip map layoutCases $ \(rule, example) -> testCase rule $
      [ Text.unwords (map (Text.pack . show) [x, y, w, h])
      | Fill (Rect (Two x y) (Two w h)) _ <- frameOps (layout (inputs 300 200) { inScale = Scale 1 1 } example Nothing) ] @?= boxes example
  , testCase "can't reach what a later stack child covers" $
      map focusPath (frameFocus (frame 10 4 (stack
        [ Tappable (Action 1) (text "under")
        , styled (\s -> s { wsBackgroundColor = Just (Color 0 0 0 255) }) (Tappable (Action 2) (text "over")) ])))
        @?= [[1]]
  , testCase "gives a tap and a long press to the closest widget that handles it" $
      map focusTarget (frameFocus (frame 10 4 (Tappable (Action 1) (LongPressable (Action 2) (column
        [Tappable (Action 3) (text "tap"), LongPressable (Action 4) (text "hold"), text "neither"])))))
        @?= [Tap (Just (Action tap)) (Just (Action hold)) | (tap, hold) <- [(1, 2), (3, 2), (1, 4)]]
  , testCase "can't scroll to what is under something that covers everything" $ do
      let list = scrollColumn (map (\i -> Tappable (Action i) (text "row")) [1 .. 5])
          over = styled (\s -> s { wsBackgroundColor = Just (Color 0 0 0 128) }) (text "over")
          covered = frame 5 2 (stack [list, over])
      map (length . frameFocus) [frame 5 2 list, covered] @?= [5, 0]
      map (isEmpty . viewVisible) (frameViewports covered) @?= [True]
  , testCase "draws a border if there is a padding for it" $ do
      let bordered padding = frame 7 3 (styled (\s -> s { wsBorderColor = Just (Color 0 0 0 255), wsPadding = padding }) (text "a"))
      written (bordered Nothing) @?= [(0, 0, "a")]
      written (bordered (Just 24)) @?= [(0, 0, "\x250c\x2500\x2500\x2500\x2500\x2500\x2510"), (0, 2, "\x2514\x2500\x2500\x2500\x2500\x2500\x2518"), (0, 1, "\x2502"), (6, 1, "\x2502"), (3, 1, "a")]
  , testCase "keeps a chat at its end" $
      written (frame 5 2 (chat Nothing 0 "" [1 .. 5]))
        @?= [(0, 0, "4"), (0, 1, "5")]
  , testCase "keeps what shows of a chat when others come and go" $ do
      let away = (inputs 5 2) { inScroll = const (Just (Held (IntMap.fromList [(-1, 4), (-2, 3), (-3, 2)]))) }
      forM_ [([1 .. 5], ["3", "4"]), ([0, 1, 2, 9, 3, 4, 5], ["3", "4"]), ([1 .. 6], ["3", "4"]), ([1, 2, 3, 5, 6], ["3", "5"]), ([2, 7, 8, 9], ["8", "9"])] $ \(keys', shown') ->
        [ t | (_, _, t) <- written (layout away (chat Nothing 0 "" keys') Nothing) ] @?= shown'
  , testCase "keeps the top of a page when something on it grows" $
      forM_ [("b", [(0, 0, "b"), (0, 1, "c")]), ("b\nB", [(0, 0, "b"), (0, 1, "B")])] $ \(b, shown') ->
        written (layout (inputs 5 2) { inScroll = const (Just (Held (IntMap.fromList [(0, 1), (1, 2)]))) } (scrollColumn (map text ["a", b, "c", "d"])) Nothing)
          @?= shown'
  , testCase "gives an emoji two columns, and a mark none" $
      map textWidth ["\x1f600", "e\x301", "\x0e17\x0e35\x0e48", "\x1112\x1161\x11ab"] @?= [2, 1, 1, 2]
  , testCase "leaves a gap for half of a wide character that is scrolled away" $
      written (layout (inputs 3 1) { inScroll = const (Just (At 1)) } (scrollRow [text "\x4e2d\x6587"]) Nothing)
        @?= [(0, 0, " \x6587")]
  , testCase "puts the cursor in the focused input" $
      frameCursor (layout (inputs 10 1) (TextInput (field "abc")) (Just ([], 2)))
        @?= Just (2, 0)
  , testCase "shows the end of a long text in a field of one line" $ do
      let typed' = layout (inputs 8 1) (TextInput (field "the quick brown")) (Just ([], 15))
      (written typed', frameCursor typed') @?= ([(0, 0, "k brown ")], Just (7, 0))
  , testCase "ends text cut short with an ellipsis" $
      written (frame 8 2 (styled (\s -> s { wsMaxLines = Just 1 }) (text "the quick brown fox")))
        @?= [(0, 0, "the qui\x2026")]
  , testCase "only pads with rows when there's no background" $
      written (frame 10 5 (column
        [ styled (\s -> s { wsPadding = Just 14 }) (text "a")
        , styled (\s -> s { wsPadding = Just 14, wsBackgroundColor = Just (Color 0 0 0 255) }) (text "b") ]))
        @?= [(2, 1, "a"), (2, 3, "b")]
  , testCase "shows the end of an animation" $
      written (frame 10 6 (Animated (linearAnimation 1 defaultStyle defaultStyle { wsPadding = Just 24 }) (column [text "a", text "b"])))
        @?= [(3, 1, "a"), (3, 4, "b")]
  , testCase "underlines an empty input the whole width" $
      [ (t, lookUnderline l) | Write _ _ t l <- frameOps (frame 4 1 (TextInput (field ""))) ]
        @?= [("    ", True)]
  , testCase "can tap a button" $
      map focusTarget (frameFocus (frame 20 1 (button "OK" (Action 3))))
        @?= [Tap (Just (Action 3)) Nothing]
  , testCase "orders what can be focused as it is drawn" $
      map focusPath (frameFocus (frame 20 5 (column [Tappable (Action 1) (text "a"), row [TextInput (field ""), Tappable (Action 2) (text "b")]])))
        @?= [[0], [0, 1], [1, 1]]
  ]

drawTests :: TestTree
drawTests = testGroup "drawing"
  [ testCase "keeps marks, and leaves out what would move the rest of the row" $
      map (foldMap snd) <$> painted Vty.FullColor 8 1 (frame 8 1 (text "\x301\&e\x301\x1112\x1161\x11ab\x2764\xfe0f\x200d\t|")) >>=
        (@?= ["e\x301\x1112\x1161\x11ab\x2764|   "])
  , testCase "leaves a gap for half of a wide character that something covers" $
      forM_ [(1, "aX b"), (2, "a Xb"), (3, "a\x4e2dX")] $ \(x, row') -> do
        let over = Frame [Write 0 0 "a\x4e2d\&b" plain, Write x 0 "X" plain] [] [] Nothing
        map (foldMap snd) <$> painted Vty.FullColor 4 1 over >>= (@?= [row'])
  , testCase "turns what has the focus where there are too few colours to shade it" $ do
      let focused = layout (inputs 6 1) (button "OK" (Action 3)) (Just ([], 0))
          turned = map (map ((`Vty.hasStyle` Vty.reverseVideo) . Vty.styleMask . fst))
      forM_ [(Vty.ColorMode16, True), (Vty.ColorMode240 240, True), (Vty.FullColor, False)] $ \(mode, isTurned) ->
        turned <$> painted mode 6 1 focused >>= (@?= [[isTurned]])
  , testCase "turns a light background where vty ignores its colour" $
      forM_ [(Vty.ColorMode16, True), (Vty.ColorMode240 240, False), (Vty.FullColor, False)] $ \(mode, isTurned) -> do
        let bar = frame 1 1 (styled (\s -> s { wsBackgroundColor = Just (coloursText (coloursFor True mode)) }) (text "a"))
        painted mode 1 1 bar >>= (@?= [[isTurned]]) . map (map ((`Vty.hasStyle` Vty.reverseVideo) . Vty.styleMask . fst))
  ]

-- | Get the texts and attributes in each row.
painted :: Vty.ColorMode -> Int -> Int -> Frame -> IO [[(Vty.Attr, Text.Text)]]
painted mode w h drawn = do
  pictures <- newPictures
  image <- paint (coloursFor True mode) pictures (Two w h) (frameOps drawn)
  pure [ [ (textSpanAttr s, LazyText.toStrict (textSpanText s)) | s@TextSpan {} <- toList spans ]
       | spans <- toList (displayOpsForPic (Vty.picForImage image) (w, h)) ]

-- | Test apps on a screen of 40 by 12 cells. This needs no terminal. Only one test can
-- run at a time because each test sets the functions of the platform.
eventTests :: TestTree
eventTests = dependentTestGroup "events" AllFinish
  [ testCase "taps with Enter, Space and the mouse, and goes back with Esc" $
      typed [] `given` [tab, enter, key ' ', click 2 1, esc] >>= said >>= (@?= "tapped tapped tapped back")
  , testCase "types where the cursor is, and pastes" $ do
      let app = do
            value <- newIORef ""
            actions <- newActionState
            change <- runActionM actions (createOnChange (writeIORef value))
            pure MobileApp { maContext = loggingMobileContext, maActionState = actions
                           , maView = \_ -> (\v -> TextInput (field v) { tiOnChange = change }) <$> readIORef value }
      st <- app `given` (map key "helo" <> [Vty.EvKey Vty.KLeft [], key 'l', Vty.EvPaste "a\nb"])
      line <- (!! 0) <$> screen st
      (line, frameCursor (stFrame st)) @?= ("hella bo", Just (7, 0))
  , testCase "shows an exception until the user dismisses it" $ do
      let app = typed [('e', \_ _ -> fail "broken")]
      app `given` [key 'e'] >>= screen >>= (@?= ["An error occurred", "user error (broken)", "[ Dismiss ]"]) . take 3
      app `given` [key 'e', enter] >>= screen >>= (@?= "[ Tap ]") . (!! 1)
      let lazy = do
            shown' <- newIORef "fine"
            typedAbove (\_ -> pure . text <$> readIORef shown') [('e', \_ _ -> writeIORef shown' (error "broken"))]
      lazy `given` [key 'e'] >>= screen >>= (@?= ["An error occurred", "broken"]) . take 2
  , testCase "says what it lacks" $ do
      let use user say = do
            requestPermission (userPermissionState user) PermissionLocation (say . Text.pack . show)
            secureStorageWrite (userSecureStorageState user) "key" "value" (say . Text.pack . show)
      typed [('u', use)] `given` [key 'u'] >>= said >>= (@?= "PermissionDenied StorageError")
  , testCase "tells the app of a new window size" $
      typedAbove (const (pure . text . Text.pack . show . diScreenWidth <$> getDeviceInfo)) [] `given` [Vty.EvResize 50 12]
        >>= screen >>= (@?= "400") . (!! 3)
  , testCase "leaves what one reads of a list where it is, and starts a new one at its end" $ do
      let app = do
            state <- newIORef (True, 0, [1 .. 40])
            typedAbove (\at -> (\(open, jumps, items) -> [styled (\s -> s { wsWeight = Just 1 }) (chat (Just at) jumps "item " items) | open]) <$> readIORef state)
              [ (letter, \_ _ -> modifyIORef' state change) | (letter, change) <-
                [ ('b', \(open, jumps, items) -> (open, jumps, 0 : items))
                , ('a', \(open, jumps, items) -> (open, jumps, items <> [41]))
                , ('j', \(open, jumps, items) -> (open, jumps + 1, items))
                -- Another chat can have the same date as this one.
                , ('o', \(open, jumps, items) -> (open, jumps, [ if i == 30 then i else negate i | i <- items ]))
                , ('x', \(open, jumps, items) -> (not open, jumps, items))
                , ('s', \(open, jumps, _) -> (open, jumps, [1, 2])) ] ]
          pageUp = Vty.EvKey Vty.KPageUp []
          lastItem events = (!! 10) <$> (app `given` events >>= screen)
      reading <- lastItem [pageUp]
      forM_ [ ([], "item 40"), ([pageUp, key 'b', key 'a'], reading), ([pageUp, key 'a', key 'j'], "item 41"), ([pageUp, key 'o'], "item -40")
            , ([pageUp, key 'o', key 'o'], "item 40"), ([pageUp, key 'x', key 'x'], "item 40") ] $ \(events, item') ->
        lastItem events >>= assertEqual (show events) item'
      app `given` [pageUp, pageUp, pageUp, pageUp, pageUp, pageUp, key 's'] >>= said >>= (@?= "ListMiddle ListStart ListBoth")
  , testCase "leaves a list where it is while it's hidden" $ do
      let app = do
            hidden <- newIORef False
            typedAbove (\at -> (\gone -> [Hidden gone (chat (Just at) 0 "item " [1 .. 40])]) <$> readIORef hidden)
              [('h', \_ _ -> modifyIORef' hidden not)]
          items events = filter ("item" `Text.isPrefixOf`) <$> (app `given` events >>= screen)
          pageUp = Vty.EvKey Vty.KPageUp []
      reading <- items [pageUp]
      items [] >>= assertBool "it scrolled" . (/= reading)
      items [pageUp, key 'h'] >>= (@?= [])
      items [pageUp, key 'h', pageUp, key 'h'] >>= (@?= reading)
  , testCase "scrolls to the focus in rows and columns" $ do
      let app = typedAbove (const (pure [scrollRow [ button (Text.pack (show n)) (Action (-9)) | n <- [1 .. 20 :: Int] ]])) []
      rows' <- app `given` replicate 14 tab >>= screen
      assertBool (show rows') ("[ 13 ]" `Text.isInfixOf` (rows' !! 3))
  , testCase "answers a dialog with the keys and the mouse" $ do
      let ask user say = showDialog (userDialogState user) (DialogConfig "Title" "Message" "One" Nothing (Just "Three")) (say . Text.pack . show)
          app = typed [('d', ask)]
      app `given` [key 'd'] >>= popup >>= (@?= ["Title", "", "Message", "", "[ One ] [ Three ]"])
      forM_ [([enter], "DialogButton1"), ([tab, tab, tab, key ' '], "DialogButton3"), ([esc], "DialogDismissed"), ([click 1 1, click 20 7], "DialogButton3")] $ \(events, answer') ->
        app `given` (key 'd' : events) >>= said >>= (@?= answer')
  , testCase "shows the buttons of a dialog that is too large, and goes back to the button that asked" $ do
      let ask user _ = showDialog (userDialogState user) (DialogConfig "Title" (Text.unwords (replicate 99 "word")) "Delete for everyone" (Just "Delete for me") Nothing) (\_ -> pure ())
          app = typed [('\r', ask)]
      forM_ [[tab, enter], [tab, enter, esc, key ' ']] $ \events -> do
        rows' <- app `given` events >>= popup
        drop (length rows' - 2) rows' @?= ["[ Delete for everyone ]", "[ Delete for me ]"]
  , testCase "scrolls a sheet to the item with the focus" $ do
      let ask user say = showBottomSheet (userBottomSheetState user) (BottomSheetConfig "Title" [ "item " <> Text.pack (show n) | n <- [0 .. 30 :: Int] ]) (say . Text.pack . show)
          down = key 'b' : replicate 20 (Vty.EvKey Vty.KDown [])
      rows' <- typed [('b', ask)] `given` down >>= screen
      assertBool (show rows') (any ("item 20" `Text.isInfixOf`) rows')
      typed [('b', ask)] `given` (down <> [enter]) >>= said >>= (@?= "BottomSheetItemSelected 20")
  , testCase "asks again where to save a file until that works" $ withSystemTempDirectory "save" $ \dir -> do
      let save _ _ = writeFile (dir </> "export") "secret" >> saveFile (dir </> "export") "../na\ESC\nme" "text/plain"
          to path = Vty.EvKey (Vty.KChar 'u') [Vty.MCtrl] : Vty.EvPaste (Text.encodeUtf8 (Text.pack (dir </> path))) : [enter]
          saving events = typed [('s', save)] `given` (key 's' : events)
      forM_ [("none/saved", "does not exist"), ("export", "exists already")] $ \(path, reason) ->
        saving (to path) >>= popup >>= (@?= reason) . (!! 3)
      saving (to "none/saved" <> to "saved") >>= popup >>= (@?= [])
      readFile (dir </> "saved") >>= (@?= "secret")
      (`mod` 0o1000) . fileMode <$> getFileStatus (dir </> "saved") >>= (@?= 0o600)
      doesFileExist (dir </> "export") >>= (@?= False)
      -- The name can come from somebody else.
      setEnv "HOME" dir
      _ <- saving [enter]
      readFile (dir </> "name") >>= (@?= "secret")
  , testCase "opens a notification with the keys" $ do
      let notify _ _ = showNotification (Notification "key" "" "" "Friend" ["hello"] MessageNotification)
          app = typed [('n', notify)]
      app `given` [key 'n'] >>= screen >>= (@?= "\x25cf Friend: hello") . (!! 11)
      app `given` [key 'n', tab, tab, enter] >>= said >>= (@?= "opened key")
  ]
  where
    said st = (!! 2) <$> screen st
    popup st = (\rows' -> [ Text.strip t | [_, t, _] <- map (Text.splitOn "\x2502") rows' ]) <$> screen st
    enter = Vty.EvKey Vty.KEnter []
    esc = Vty.EvKey Vty.KEsc []
    tab = key '\t'
    key c = Vty.EvKey (Vty.KChar c) []
    click x y = Vty.EvMouseDown x y Vty.BLeft []

-- | Send events to an app. We also answer the requests of the app after each event.
given :: IO MobileApp -> [Vty.Event] -> IO St
given app events = do
  requests <- newIORef []
  install (Settings True True) (\request -> modifyIORef' requests (<> [request]))
  let settle st = readIORef requests >>= \case
        []             -> pure st
        request : rest -> writeIORef requests rest >> execStateT (answer request) st >>= settle
  st <- begin (const Nothing) (coloursFor True Vty.FullColor) (Two 40 12) =<< app
  foldM (\now event -> execStateT (handle event) now >>= settle) st events

-- | Get the text in each row.
screen :: St -> IO [Text.Text]
screen st = map (Text.stripEnd . foldMap snd) <$> painted Vty.FullColor (wide (stSize st)) (high (stSize st)) (stFrame st)

appTests :: IO TestTree
appTests = testGroup "app" <$> sequence
  [ let evil = "\ESC]52;c;aGk=\a"
        app = typedAbove (const (pure [text evil, Image (ImageConfig (ImageFile (Text.unpack evil)) ScaleFit)]))
          [ ('s', \_ _ -> setServiceStatus (evil <> "status"))
          , ('n', \_ _ -> showNotification (Notification "key" "" "" evil [evil <> "note"] MessageNotification))
          , ('d', \user _ -> showDialog (userDialogState user) (DialogConfig evil (evil <> "message") evil (Just evil) Nothing) (\_ -> pure ()))
          , ('b', \user _ -> showBottomSheet (userBottomSheetState user) (BottomSheetConfig evil [evil <> "item"]) (\_ -> pure ()))
          , ('p', \_ _ -> saveFile "none" (evil <> "name") "") ]
    in inTerminal "can't be made to control the terminal by a text" app
      [ ("Tab: move", keys "s"), ("status", keys "n"), ("note", keys "d"), ("message", keys "\rb"), ("item", keys "\rp"), ("name", keys "\DC1") ] $ \run -> do
        endsWell run
        assertBool (show (shown run)) (not ("\ESC]52" `BS.isInfixOf` shown run))
  , let note line = Notification "key" "" "" "Friend" [line] MessageNotification
    in inTerminal "rings for a notification, but not when it is updated"
      (typed [('n', \_ _ -> showNotification (note "hello")), ('u', \_ _ -> updateNotification (note "hi"))])
      [("Tab: move", keys "n"), ("Friend: hello", keys "u"), ("Friend: hi", keys "\DC1")] $ \run ->
        BS.count 7 (shown run) @?= 1
  , inTerminal "runs the demo" demo
      [("A note", keys "milk\r"), ("milk", keys "\t\t\r"), ("Delete all notes?", keys "\r"), ("A note", keys "\DC1")] endsWell
  , inTerminal "stops the app and gives the terminal back when it is asked to end"
      (typed [('p', \_ say -> putStrLn "printed" >> say "done")])
      [("Tab: move", keys "p"), ("done", signalProcess sigTERM . program)] $ \run -> do
        endsWell run
        assertBool (show (shown run)) ("\ESC[?1049l" `BS.isInfixOf` shown run && not ("printed" `BS.isInfixOf` shown run))
        map (`BS.isInfixOf` logged run) ["printed", "Pause", "Stop", "Destroy"] @?= [True, True, True, True]
  , inTerminal "gives the terminal back and says why when the app can't start" (fail "no app") [] $ \run -> do
      ended run @?= Just (Exited (ExitFailure 1))
      assertBool (show (shown run)) ("no app" `BS.isInfixOf` snd (BS.breakSubstring "\ESC[?1049l" (shown run)))
  , inTerminal "asks for presses of the mouse alone, not for its way with a button held" (typed [])
      [("Tab: move", keys "\DC1")] $ \run ->
        assertBool (show (shown run)) ("\ESC[?1002l\ESC[?1000h" `BS.isInfixOf` shown run)
  ]

data Run = Run
  { shown  :: ByteString
    -- ^ Everything that the terminal got.
  , logged :: ByteString
  , ended  :: Maybe ProcessStatus
    -- ^ Nothing if we had to kill the app.
  }

endsWell :: Run -> Assertion
endsWell run = ended run @?= Just (Exited ExitSuccess)

data Terminal = Terminal
  { keyboard :: Handle
  , program  :: ProcessID
  }

keys :: ByteString -> Terminal -> IO ()
keys pressed terminal = BS.hPut (keyboard terminal) pressed >> hFlush (keyboard terminal)

-- | Run an app in a new pseudo-terminal. Each step waits for a text and then does
-- something.
inTerminal :: TestName -> IO MobileApp -> [(ByteString, Terminal -> IO ())] -> (Run -> Assertion) -> IO TestTree
inTerminal name app steps check = withSystemTempDirectory "terminal" $ \dir -> do
  (master, slave) <- openPseudoTerminal
  child <- forkProcess $ do
    forM_ [stdInput, stdOutput, stdError] (dupTo slave)
    callCommand "stty rows 12 columns 60"
    setEnv "TERM" "xterm-256color"
    forM_ ["HOME", "XDG_DATA_HOME"] (`setEnv` dir)
    runTerminal (terminalConfig "test") app
  closeFd slave
  terminal <- (`Terminal` child) <$> fdToHandle master
  seen <- newIORef BS.empty
  let -- Reading fails when the app has ended.
      till done got
        | done got = pure ()
        | otherwise = do
            new <- either (\e -> const BS.empty (e :: IOException)) id <$> try (BS.hGetSome (keyboard terminal) 4096)
            modifyIORef' seen (<> new)
            unless (BS.null new) (till done (got <> new))
  status <- fmap join . timeout 20000000 $ do
    forM_ steps $ \(what, act) -> till (what `BS.isInfixOf`) BS.empty >> act terminal
    till (const False) BS.empty
    getProcessStatus True False child
  when (isNothing status) (signalProcess sigKILL (program terminal))
  run <- Run <$> readIORef seen <*> BS.readFile (dir </> "test" </> "log.txt") <*> pure status
  pure (testCase name (check run))

-- | An app with an action for each letter, and one for the button (@\\r@). It shows all
-- messages from the actions.
typed :: [(Char, UserState -> (Text.Text -> IO ()) -> IO ())] -> IO MobileApp
typed = typedAbove (const (pure []))

typedAbove :: (OnScroll -> IO [Widget]) -> [(Char, UserState -> (Text.Text -> IO ()) -> IO ())] -> IO MobileApp
typedAbove others does = do
  actions <- newActionState
  said <- newIORef []
  user <- newIORef Nothing
  let say line = modifyIORef' said (line :)
      run letters = readIORef user >>= mapM_ (\u -> sequence_ [ act u say | letter <- letters, Just act <- [lookup letter does] ])
  (tap, at, change) <- runActionM actions $ (,,)
    <$> createAction (say "tapped" >> run "\r")
    <*> createOnScroll (say . Text.pack . show)
    <*> createOnChange (run . Text.unpack)
  pure MobileApp
    { maContext = loggingMobileContext { onBack = True <$ say "back", onNotificationOpened = say . ("opened " <>) }
    , maActionState = actions
    , maView = \u -> do
        writeIORef user (Just u)
        lines' <- readIORef said
        column . ([TextInput (field "") { tiOnChange = change }, button "Tap" tap, text (Text.unwords (reverse lines'))] <>) <$> others at
    }

inputs :: Int -> Int -> Inputs
inputs w h = Inputs defaultScale (Two w h) (const Nothing) (const Nothing)

frame :: Int -> Int -> Widget -> Frame
frame w h widget = layout (inputs w h) widget Nothing

written :: Frame -> [(Int, Int, Text.Text)]
written f = [ (x, y, t) | Write x y t _ <- frameOps f ]

styled :: (WidgetStyle -> WidgetStyle) -> Widget -> Widget
styled f = Styled (f defaultStyle)

-- | Build a list of numbers that stays at the end.
chat :: Maybe OnScroll -> Int -> Text.Text -> [Int] -> Widget
chat change jumps before items = LazyColumn LazyConfig
  { lcItems = [ keyedItem i (text (before <> Text.pack (show i))) | i <- items ]
  , lcAtEnd = True, lcOnScroll = change, lcJump = Jump jumps Nothing }

-- | Get the labels of the boxes in a layout case.
boxes :: Widget -> [Text.Text]
boxes = \case
  Labelled place child | place /= "screen" -> [place]
                       | otherwise         -> boxes child
  Styled _ child                           -> boxes child
  Column settings                          -> concatMap (boxes . liWidget) (lsWidgets settings)
  Row settings                             -> concatMap (boxes . liWidget) (lsWidgets settings)
  Stack items                              -> concatMap (boxes . liWidget) items
  _                                        -> []

field :: Text.Text -> TextInputConfig
field value = TextInputConfig InputText "" "" value (OnChange 0) Nothing Nothing False
