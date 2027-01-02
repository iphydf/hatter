{-# LANGUAGE ForeignFunctionInterface #-}
{-# LANGUAGE ImportQualifiedPost      #-}
{-# LANGUAGE LambdaCase               #-}
{-# LANGUAGE OverloadedStrings        #-}
{-# LANGUAGE ScopedTypeVariables      #-}
{-# LANGUAGE TupleSections            #-}
{-# LANGUAGE TypeApplications         #-}
-- | Hatter's platform calls, answered in a terminal. Those that need the
-- user come to the terminal as requests.
module Hatter.Terminal.Platform
  ( Request (..)
  , Settings (..)
  , install
  , setFilesDir
  , setScreenWidth
  , setDeviceName
  , keepKeyIn
  , readKey
  , modernWidths
  , logLine
  ) where

import Codec.Picture (Image (..))
import Control.Concurrent (forkIO)
import Control.Exception (IOException, SomeException, catch, displayException, finally, fromException, try)
import Control.Monad (forM_, unless, void, when, (<=<), (>=>))
import Data.Bool (bool)
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.ByteString.Base64 qualified as Base64
import Data.ByteString.Lazy qualified as LBS
import Data.CaseInsensitive qualified as CI
import Data.Char (isAlphaNum, isControl, ord)
import Data.IORef (atomicModifyIORef', newIORef, writeIORef)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text
import Data.Time (defaultTimeLocale, formatTime, getZonedTime)
import Data.Time.Clock.POSIX (getPOSIXTime)
import Data.Vector.Storable qualified as SV
import Data.Word (Word32, Word8)
import Foreign.C.String (CString, newCString)
import Foreign.C.Types (CInt (..))
import Foreign.Marshal.Alloc (mallocBytes)
import Foreign.Marshal.Array (peekArray)
import Foreign.Marshal.Utils (copyBytes, fromBool)
import Foreign.Ptr (FunPtr, Ptr, castPtr, nullPtr)
import Foreign.Storable (poke)
import Graphics.Vty.UnicodeWidthTable.Install (installUnicodeWidthTable, isCustomTableReady)
import Graphics.Vty.UnicodeWidthTable.Query (buildUnicodeWidthTable)
import Hatter.AppContext (AppContext)
import Hatter.Entry (haskellOnBottomSheetResult, haskellOnDialogResult, haskellOnFilePicked, haskellOnHttpResult,
                     haskellOnPicturePicked, haskellRenderUI)
import Hatter.FilesDir (getAppFilesDir)
import Hatter.Lifecycle (platformLog)
import Hatter.Marshal (newPath, peekBytes, peekMaybeText, peekPath, peekText, withPath, withText)
import Hatter.Notification (NotificationShow)
import Hatter.Permission (Permission (..), permissionToInt)
import Network.HTTP.Client qualified as Http
import Network.HTTP.Client.TLS (newTlsManager)
import Network.HTTP.Types (statusCode)
import System.Directory (copyFile, createDirectoryIfMissing, doesDirectoryExist, doesFileExist, doesPathExist, getFileSize,
                         getHomeDirectory, makeAbsolute, removeFile)
import System.FilePath (takeDirectory, takeFileName, (</>))
import System.IO (IOMode (..), hClose, hFlush, stderr, withFile)
import System.Posix.Files (createLink, ownerReadMode, ownerWriteMode, removeLink, rename, setFileMode, unionFileModes)
import System.Posix.IO (OpenFileFlags (..), OpenMode (..), closeFd, defaultFileFlags, fdToHandle, openFd)
import System.Posix.Process (getProcessID)
import System.Posix.Unistd (SystemID (..), fileSynchronise, getSystemID)
import System.Process (CreateProcess (..), StdStream (..), createProcess, proc)

import Hatter.Terminal.Picture

-- | A request from Hatter to the terminal.
data Request
  = Call (Ptr AppContext -> IO ())
    -- ^ Run this between two events. Entry points of Hatter need the context.
  | ShowDialog Text Text [(Text, IO ())] (IO ())
    -- ^ The title, the message, the buttons and the action for Esc.
  | ShowSheet Text [(Text, IO ())] (IO ())
    -- ^ The title, the items and the action for Esc.
  | AskPath Text FilePath (FilePath -> IO (Ptr AppContext -> IO ())) (IO ())
    -- ^ The question, a suggested path, the action for the path and the action at the
    -- end. If the first action fails, we ask again. Otherwise, we call the entry point
    -- that it returns.
  | Notify Bool Text Text
    -- ^ Whether to alert the user, the key, and the text.
  | Unnotify Text
  | Status Text
  | Quit
    -- ^ We got a signal, e.g. because the terminal was closed.

data Settings = Settings
  { settingDark    :: Bool
  , settingClock24 :: Bool
  }

type Entry = Ptr AppContext -> IO ()
type DialogShow = Ptr AppContext -> CInt -> CString -> CString -> CString -> CString -> CString -> IO ()
type SheetShow = Ptr AppContext -> CInt -> CString -> CString -> IO ()
type HttpRequest = Ptr AppContext -> CInt -> CInt -> CString -> CString -> Ptr Word8 -> CInt -> IO ()
type Text1 = CString -> IO ()
type Text2 = CString -> CString -> IO ()
type Text3 = CString -> CString -> CString -> IO ()
type Answer = IO CInt
type PicturePick = Ptr CInt -> CInt -> CInt -> IO ()
type ImageSize = CString -> Ptr CInt -> Ptr CInt -> IO CInt
type PicturePixels = CString -> CInt -> Ptr CInt -> Ptr CInt -> IO (Ptr Word8)
type PictureShrink = CString -> CString -> CInt -> IO CInt
type GetKey = Ptr Word8 -> IO CInt

foreign import ccall "wrapper" entry :: Entry -> IO (FunPtr Entry)
foreign import ccall "wrapper" dialogShow :: DialogShow -> IO (FunPtr DialogShow)
foreign import ccall "wrapper" sheetShow :: SheetShow -> IO (FunPtr SheetShow)
foreign import ccall "wrapper" httpRequest :: HttpRequest -> IO (FunPtr HttpRequest)
foreign import ccall "wrapper" notificationShow :: NotificationShow -> IO (FunPtr NotificationShow)
foreign import ccall "wrapper" text1 :: Text1 -> IO (FunPtr Text1)
foreign import ccall "wrapper" text2 :: Text2 -> IO (FunPtr Text2)
foreign import ccall "wrapper" text3 :: Text3 -> IO (FunPtr Text3)
foreign import ccall "wrapper" answer :: Answer -> IO (FunPtr Answer)
foreign import ccall "wrapper" picturePick :: PicturePick -> IO (FunPtr PicturePick)
foreign import ccall "wrapper" imageSizeOf :: ImageSize -> IO (FunPtr ImageSize)
foreign import ccall "wrapper" picturePixels :: PicturePixels -> IO (FunPtr PicturePixels)
foreign import ccall "wrapper" pictureShrink :: PictureShrink -> IO (FunPtr PictureShrink)
foreign import ccall "wrapper" getKey :: GetKey -> IO (FunPtr GetKey)

foreign import ccall "hatter_register_absent" c_registerAbsent :: Word32 -> IO ()
foreign import ccall "dialog_register_impl" c_dialog :: FunPtr DialogShow -> IO ()
foreign import ccall "bottom_sheet_register_impl" c_sheet :: FunPtr SheetShow -> IO ()
foreign import ccall "http_register_impl" c_http :: FunPtr HttpRequest -> IO ()
foreign import ccall "hatter_terminal_register_notifications" c_notifications
  :: FunPtr NotificationShow -> FunPtr Text1 -> FunPtr Text1 -> IO ()
foreign import ccall "redraw_register_impl" c_redraw :: FunPtr Entry -> IO ()
foreign import ccall "picture_register_impl" c_picture :: FunPtr PicturePixels -> FunPtr PictureShrink -> IO ()
foreign import ccall "hatter_terminal_register_ui" c_ui
  :: FunPtr Answer -> FunPtr Answer -> FunPtr Text1 -> FunPtr Text2 -> FunPtr Text2
  -> FunPtr PicturePick -> FunPtr Text3 -> FunPtr Text2 -> FunPtr Text1 -> FunPtr ImageSize -> IO ()

foreign import ccall "setAppFilesDir" c_setAppFilesDir :: CString -> IO ()
foreign import ccall "setDeviceScreenWidth" c_setScreenWidth :: CString -> IO ()
foreign import ccall "setDeviceName" c_setDeviceName :: CString -> IO ()
foreign import ccall "database_key_register_impl" c_databaseKey :: FunPtr GetKey -> IO ()
foreign import ccall unsafe "hatter_terminal_width" c_width :: CInt -> IO CInt

-- | Answers the platform calls, sending what needs the user. The bridges
-- keep the functions for good.
install :: Settings -> (Request -> IO ()) -> IO ()
install settings send = do
  -- The terminal has a silent microphone, because calls need one.
  c_registerAbsent (sum (map ((2 ^) . permissionToInt) [PermissionMicrophone, PermissionStorage]))
  waiting <- newIORef False
  c_redraw =<< entry (\app -> do
    -- One redraw is enough for all requests before it.
    already <- atomicModifyIORef' waiting (True,)
    unless already (send (Call (\_ -> writeIORef waiting False >> haskellRenderUI app))))
  c_dialog =<< dialogShow (\app request title message first second third -> do
    dialog <- ShowDialog <$> peekText title <*> peekText message
    labels <- mapM peekMaybeText [first, second, third]
    let result = haskellOnDialogResult app request
        buttons = [ (label, result code) | (code, Just label) <- zip [0 ..] labels, not (Text.null label) ]
        dismiss = result 3
    -- If there are none, we add one that dismisses the dialog.
    send (dialog (if null buttons then [("OK", dismiss)] else buttons) dismiss))
  c_sheet =<< sheetShow (\app request title items -> do
    sheet <- ShowSheet <$> peekText title
    labels <- Text.lines <$> peekText items
    let result = haskellOnBottomSheetResult app request
    send (sheet (zip labels (map result [0 ..])) (result (-1))))
  manager <- newTlsManager
  c_http =<< httpRequest (\app request method url headers body size -> do
    ask <- fetch manager (methodName method) <$> peekText url <*> peekText headers <*> peekBytes body size
    void . forkIO $ do
      (code, status, headers', body') <- ask
      send . Call $ \_ -> withText headers' $ \text -> BS.useAsCStringLen body' $ \(bytes, count) ->
        haskellOnHttpResult app request code status text (castPtr bytes) (fromIntegral count))
  notify <- notificationShow (\key _ _ title body _ alert -> do
    notification <- Notify (alert /= 0) <$> peekText key
    line <- (\t b -> t <> ": " <> Text.replace "\n" " \x00b7 " b) <$> peekText title <*> peekText body
    send (notification line))
  unnotify <- text1 (peekText >=> send . Unnotify)
  status <- text1 (peekText >=> send . Status)
  c_notifications notify unnotify status
  pixels' <- picturePixels pixels
  shrink' <- pictureShrink shrink
  c_picture pixels' shrink'
  dark <- answer (pure (fromBool (settingDark settings)))
  clock <- answer (pure (fromBool (settingClock24 settings)))
  -- Don't write this to the terminal while we draw.
  copy <- text1 (peekText >=> \copied -> send (Call (\_ -> toClipboard copied)))
  let askPath question suggested act = send . AskPath question suggested (act <=< atHome)
  pickFile <- text2 (\purpose _ -> peekText purpose >>= \what -> askPath "Pick a file" "" (pick what) (pure ()))
  pickPicture <- picturePick (\sides count limit -> do
    s <- peekArray (fromIntegral count) sides
    askPath "Pick a picture" "" (pickSquare (map fromIntegral s) (fromIntegral limit)) (pure ()))
  save <- text3 (\path name _ -> do
    file <- peekPath path
    suggested <- downloadPath . Text.unpack =<< peekText name
    -- We delete the file of the app even if the user cancels.
    askPath "Save as" suggested (saveTo file) (quietly (removeFile file)))
  openFile <- text2 (\path _ -> peekPath path >>= open)
  openUri <- text1 (peekText >=> open . Text.unpack)
  size <- imageSizeOf (\path width height -> peekPath path >>= pictureSize >>= \case
    Just (w, h) -> 1 <$ (poke width (fromIntegral w) >> poke height (fromIntegral h))
    Nothing -> pure 0)
  c_ui dark clock copy pickFile pickFile pickPicture save openFile openUri size

-- | A line in the log, with the time.
logLine :: Text -> IO ()
logLine line = do
  now <- getZonedTime
  platformLog (Text.pack (formatTime defaultTimeLocale "%H:%M:%S " now) <> line)

-- | Logs what goes wrong.
quietly :: IO () -> IO ()
quietly act = act `catch` \e -> logLine (Text.pack (displayException (e :: SomeException)))

methodName :: CInt -> ByteString
methodName = \case
  1 -> "POST"
  2 -> "PUT"
  3 -> "DELETE"
  _ -> "GET"

-- | Do a request. This returns the result code of Hatter, the status, the headers or
-- the error, and the body.
fetch :: Http.Manager -> ByteString -> Text -> Text -> ByteString -> IO (CInt, CInt, Text, ByteString)
fetch manager method url headers body = do
  logLine ("http " <> Text.decodeUtf8Lenient method <> " " <> url)
  result@(code, status, headers', body') <- flip catch (pure . failed) $ do
    request <- Http.parseRequest (Text.unpack url)
    response <- flip Http.httpLbs manager request
      { Http.method = method
      , Http.requestHeaders =
          [ (CI.mk (Text.encodeUtf8 k), Text.encodeUtf8 (Text.strip (Text.drop 1 v)))
          | line <- Text.lines headers, let (k, v) = Text.breakOn ":" line, not (Text.null v) ]
      , Http.requestBody = Http.RequestBodyBS body
      }
    pure ( 0
         , fromIntegral (statusCode (Http.responseStatus response))
         , Text.concat [ Text.decodeUtf8Lenient (CI.original k) <> ": " <> Text.decodeUtf8Lenient v <> "\n"
                       | (k, v) <- Http.responseHeaders response ]
         , LBS.toStrict (Http.responseBody response) )
  logLine $ "http \x2192 " <> if code == 0
    then Text.pack (show status <> ", " <> show (BS.length body') <> " bytes")
    else headers'
  pure result
  where
    failed err = case fromException err of
      Just (Http.HttpExceptionRequest _ Http.ResponseTimeout)   -> timedOut
      Just (Http.HttpExceptionRequest _ Http.ConnectionTimeout) -> timedOut
      _ -> (1, 0, Text.pack (show (err :: SomeException)), "")
    timedOut = (2, 0, "Timed out", "")

-- | Terminals put a text on the clipboard when they see this.
toClipboard :: Text -> IO ()
toClipboard copied = do
  logLine ("copy " <> Text.pack (show (Text.length copied)) <> " characters")
  quietly $ withFile "/dev/tty" WriteMode $ \tty ->
    BS.hPut tty ("\ESC]52;c;" <> Base64.encode (Text.encodeUtf8 copied) <> "\a")

-- | Open a file or an address in another program.
open :: String -> IO ()
open target = do
  logLine ("open " <> Text.pack target)
  quietly $ void $ createProcess (proc "xdg-open" [target])
    { std_in = NoStream, std_out = UseHandle stderr, std_err = UseHandle stderr }

-- | Expand @~/@ at the start of a path.
atHome :: FilePath -> IO FilePath
atHome = \case
  '~' : '/' : path -> (</> path) <$> getHomeDirectory
  path -> pure path

-- | Get a path for a download. We ignore directories and control characters in the
-- name, because it can come from somebody else.
downloadPath :: String -> IO FilePath
downloadPath name = do
  home <- getHomeDirectory
  downloads <- doesDirectoryExist (home </> "Downloads")
  pure ((if downloads then home </> "Downloads" else home) </> takeFileName (filter (not . isControl) name))

-- | Copies a file. Only the user may read the copy, because it may contain
-- secrets.
saveTo :: FilePath -> FilePath -> IO Entry
saveTo from to = do
  taken <- doesPathExist to
  when taken (ioError (userError "exists already"))
  logLine ("saving " <> Text.pack to)
  setFileMode from (ownerReadMode `unionFileModes` ownerWriteMode)
  (\_ -> pure ()) <$ copyFile from to

-- | Give the app a copy of the file that the user picked for a purpose. The app
-- can move or delete it.
pick :: Text -> FilePath -> IO Entry
pick purpose path = do
  source <- makeAbsolute path
  now <- getPOSIXTime
  dir <- (</> "picked" </> show (round (now * 1000000) :: Integer)) <$> getAppFilesDir
  let name = takeFileName source
      -- Paths stay ASCII, as Hatter promises.
      copied = dir </> map (\c -> if c < '\x80' && (isAlphaNum c || c `elem` ("._-" :: String)) then c else '_') name
  createDirectoryIfMissing True dir
  copyFile source copied
  size <- getFileSize copied
  pure $ \app -> withText purpose $ \cpurpose -> withPath copied $ \cpath -> withText (Text.pack name) $ \cname ->
    haskellOnFilePicked app cpurpose cpath cname (fromIntegral size)

-- | Give the app a picked picture as a square PNG.
pickSquare :: [Int] -> Int -> FilePath -> IO Entry
pickSquare sides limit path = BS.readFile path >>= decode >>= \case
  Nothing -> ioError (userError "not a picture")
  Just image -> pure $ \app -> forM_ (squared sides limit image) $ \png -> BS.useAsCStringLen png $ \(bytes, count) ->
    haskellOnPicturePicked app (castPtr bytes) (fromIntegral count)

-- | Where the app keeps its files. Hatter keeps the string.
setFilesDir :: FilePath -> IO ()
setFilesDir dir = newPath dir >>= c_setAppFilesDir

-- | In density-independent pixels, as the app sees it.
setScreenWidth :: Double -> IO ()
setScreenWidth width = newCString (show (round width :: Int)) >>= c_setScreenWidth

-- | Make vty use the character widths of the C library. The table in vty is older
-- than emoji. We still use that table for characters that the C library doesn't
-- know (-1).
modernWidths :: IO ()
modernWidths = isCustomTableReady >>= \ready -> unless ready $
  buildUnicodeWidthTable (fmap fromIntegral . c_width . fromIntegral . ord) '\x1ffff' >>= installUnicodeWidthTable

-- | The device name here is the host name. Hatter keeps the string.
setDeviceName :: IO ()
setDeviceName = nodeName <$> getSystemID >>= \name -> unless (null name) (newCString name >>= c_setDeviceName)

-- | Get the database key from this file when the app asks for it.
keepKeyIn :: FilePath -> IO ()
keepKeyIn path = c_databaseKey =<< getKey (\out -> try (readKey path) >>= \case
  Right key | BS.length key == 32 -> 1 <$ BS.useAsCStringLen key (\(bytes, size) -> copyBytes out (castPtr bytes) size)
  Right _ -> pure 0
  Left (_ :: SomeException) -> pure 0)

-- | The database key in a file only the user can read, made the first time.
readKey :: FilePath -> IO ByteString
readKey path = do
  exists <- doesFileExist path
  unless exists $ withFile "/dev/urandom" ReadMode (`BS.hGet` 32) >>= keep
  BS.readFile path
  where
    -- On the disk before it has its name, as what it encrypts is kept as
    -- soon as it's made: else a crash may leave the name with nothing.
    keep key = do
      made <- (\pid -> path <> "." <> show pid) <$> getProcessID
      -- Left by a start that crashed.
      void (try @IOException (removeLink made))
      fd <- openFd made WriteOnly defaultFileFlags
        { exclusive = True, creat = Just (unionFileModes ownerReadMode ownerWriteMode) }
      handle <- fdToHandle fd
      (BS.hPut handle key >> hFlush handle >> fileSynchronise fd) `finally` hClose handle
      -- Only if no other start made one meanwhile, whose key may be in use.
      try @IOException (createLink made path) >>= \case
        Right () -> removeLink made
        Left _ -> doesFileExist path >>= bool (rename made path) (removeLink made)
      synchronised (takeDirectory path)
    synchronised dir = do
      fd <- openFd dir ReadOnly defaultFileFlags { directory = True }
      fileSynchronise fd `finally` closeFd fd

-- | RGBA pixels, halved until there are at most so many.
pixels :: PicturePixels
pixels cpath most pw ph = peekPath cpath >>= readPicture >>= \case
  Nothing -> pure nullPtr
  Just picture -> do
    let Image w h bytes = halved (fromIntegral most) picture
    out <- mallocBytes (SV.length bytes)
    SV.unsafeWith bytes $ \src -> copyBytes out src (SV.length bytes)
    poke pw (fromIntegral w)
    poke ph (fromIntegral h)
    pure out

-- | Returns 0 if the file isn't a picture or can't be written.
shrink :: PictureShrink
shrink cpath cout longest = do
  out <- peekPath cout
  peekPath cpath >>= readPicture >>= maybe (pure 0) (fmap (either (\(_ :: SomeException) -> 0) id) . try . shrunk out (fromIntegral longest))
