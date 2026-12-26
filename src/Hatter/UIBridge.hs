{-# LANGUAGE ForeignFunctionInterface #-}
-- | Low-level FFI bindings to the C UI bridge (@cbits/ui_bridge.c@).
--
-- These functions delegate to platform-native implementations on
-- Android/iOS and fall back to stderr stubs on desktop. Call them on the UI
-- thread (from event handlers and while rendering).
module Hatter.UIBridge
  ( NodeType(..)
  , StrProp(..)
  , NumProp(..)
  , EventType(..)
  , FontStyle(..)
  , code
  , styleCode
  , unlimited
  , createNode
  , setStrProp
  , setNumProp
  , setImageData
  , setHandler
  , addChild
  , removeChild
  , destroyNode
  , setRoot
  , clear
  , isDarkMode
  , is24HourClock
  , copyToClipboard
  , MimeType(..)
  , pickFile
  , openFile
  , openUri
  , pickFiles
  , pickPicture
  , saveFile
  , imageSize
  , capturePicture
  , colorCount
  , fontCount
  , systemColors
  , systemFontSizes
  )
where

import Control.Monad (when)
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.Char (isLower, toLower)
import Data.Int (Int32)
import Data.Maybe (fromMaybe)
import Data.String (IsString)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Word (Word32, Word8)
import Foreign.C.String (CString)
import Foreign.C.Types (CInt(..), CDouble(..))
import Foreign.Marshal.Alloc (alloca)
import Foreign.Marshal.Array (allocaArray, peekArray, withArrayLen)
import Foreign.Storable (Storable, peek)
import Foreign.Ptr (Ptr, castPtr)
import Hatter.Lifecycle (platformLog)
import Hatter.Marshal (withText, withPath)
import Unwitch.Convert.Int qualified as Int
import Unwitch.Convert.Int32 qualified as Int32
import Unwitch.Convert.CInt qualified as CInt

-- | Widget node types corresponding to @UI_NODE_*@ in @UIBridge.h@.
data NodeType
  = NodeText
  | NodeButton
  | NodeColumn
  | NodeRow
  | NodeTextInput
  | NodeScrollView
  | NodeImage
  | NodeMapView
  | NodeWebView
  | NodeStack
  | NodeHorizontalScrollView
  | NodeLazyColumn
  | NodeSwitch
  | NodeBadge
  deriving (Show, Eq, Enum, Bounded)

-- | The text properties, for 'setStrProp': @UI_PROP_*@ in @UIBridge.h@.
data StrProp
  = PropText
  | PropColor
  | PropHint
  | PropBgColor
  | PropImageResource
  | PropImageFile
  | PropWebViewUrl
  | PropImageStream
  | PropLabel
  | PropBorderColor
  | PropFieldLabel
  deriving (Show, Eq, Enum, Bounded)

-- | The number properties, for 'setNumProp': @UI_PROP_*@ in @UIBridge.h@.
data NumProp
  = PropFontSize
  | PropPadding
  | PropInputType
  | PropGravity
  | PropScaleType
  | PropMapLat
  | PropMapLon
  | PropMapZoom
  | PropMapShowUserLoc
  | PropTranslateX
  | PropTranslateY
  | PropAutoFocus
  | PropTouchPassthrough
  | PropWidth
  | PropHeight
  | PropWeight
  | PropAlignSelf
  | PropMargin
  | PropMaxWidth
  | PropCornerRadius
  | PropKeepAtEnd
  | PropMaxLines
  | PropItemCount
  | PropScrollToEnd
  | PropFontStyle
  | PropPaddingY
  | PropCornerTopLeft
  | PropCornerTopRight
  | PropCornerBottomRight
  | PropCornerBottomLeft
  | PropChecked
  | PropEmphasis
  | PropCount
  | PropQuiet
  | PropEnabled
  | PropScrollToItem
  | PropCovered
  | PropHidden
  deriving (Show, Eq, Enum, Bounded)

-- | Event types corresponding to @UI_EVENT_*@ in @UIBridge.h@.
data EventType
  = EventClick
  | EventTextChange
  | EventLongPress
  | EventScrolled
  | EventSwipe
  deriving (Show, Eq, Enum, Bounded)

-- | Styles for 'PropFontStyle': @UI_STYLE_*@ in @UIBridge.h@.
data FontStyle
  = StyleBold
  | StyleMonospace
  | StyleItalic
  | StyleMedium
  deriving (Show, Eq, Enum, Bounded)

-- | Get the number of a constructor in @UIBridge.h@. The constructors are in
-- the same order as the numbers.
code :: (Enum a, Num number) => a -> number
code = fromIntegral . fromEnum

-- | Get the number for several styles at once. Each style has its own bit.
styleCode :: Num number => [FontStyle] -> number
styleCode = sum . map ((2 ^) . fromEnum)

-- | Set 'PropMaxWidth' or 'PropMaxLines' to this for no limit
-- (@UI_LIMIT_NONE@).
unlimited :: Double
unlimited = fromIntegral (maxBound :: Int32)

-- Raw FFI imports
foreign import ccall "ui_create_node"    c_createNode   :: CInt -> IO CInt
foreign import ccall "ui_set_str_prop"   c_setStrProp   :: CInt -> CInt -> CString -> IO ()
foreign import ccall "ui_set_num_prop"   c_setNumProp   :: CInt -> CInt -> CDouble -> IO ()
foreign import ccall "ui_set_image_data" c_setImageData :: CInt -> Ptr Word8 -> CInt -> IO ()
foreign import ccall "ui_set_handler"    c_setHandler   :: CInt -> CInt -> CInt -> IO ()
foreign import ccall "ui_add_child"      c_addChild     :: CInt -> CInt -> CInt -> IO ()
foreign import ccall "ui_remove_child"   c_removeChild  :: CInt -> CInt -> IO ()
foreign import ccall "ui_destroy_node"   c_destroyNode  :: CInt -> IO ()
foreign import ccall "ui_set_root"       c_setRoot      :: CInt -> IO ()
foreign import ccall "ui_clear"          c_clear        :: IO ()
foreign import ccall "ui_dark_mode"      c_darkMode     :: IO CInt
foreign import ccall "ui_clock24"        c_clock24      :: IO CInt
foreign import ccall "ui_copy_text"      c_copyText     :: CString -> IO ()
foreign import ccall "ui_pick_file"      c_pickFile     :: CString -> CString -> IO ()
foreign import ccall "ui_open_file"      c_openFile     :: CString -> CString -> IO ()
foreign import ccall "ui_open_uri"       c_openUri      :: CString -> IO ()
foreign import ccall "ui_pick_files"     c_pickFiles    :: CString -> CString -> IO ()
foreign import ccall "ui_pick_picture"   c_pickPicture  :: Ptr CInt -> CInt -> CInt -> IO ()
foreign import ccall "ui_save_file"      c_saveFile     :: CString -> CString -> CString -> IO ()
foreign import ccall "ui_image_size"     c_imageSize    :: CString -> Ptr CInt -> Ptr CInt -> IO CInt
foreign import ccall "ui_capture_picture" c_capturePicture :: CString -> IO ()
foreign import ccall "ui_system_colors"  c_systemColors :: Ptr Word32 -> IO CInt
foreign import ccall "ui_system_fonts"   c_systemFonts  :: Ptr CDouble -> IO CInt

-- | Create a native node of the given type. Returns an opaque node ID.
createNode :: NodeType -> IO Int32
createNode nt = do
  nodeId <- CInt.toInt32 <$> c_createNode (code nt)
  logChange ("createNode(type=" <> show (fromEnum nt) <> ") -> " <> show nodeId)
  pure nodeId

-- | Set a string property on a node.
setStrProp :: Int32 -> StrProp -> Text -> IO ()
setStrProp nodeId prop value = do
  logChange ("setStrProp(node=" <> show nodeId <> ", " <> named prop <> "=" <> shown <> ")")
  withText value $ \cstr ->
    c_setStrProp (Int32.toCInt nodeId) (code prop) cstr
 where
  -- The others can contain text from users.
  ours = prop `elem` [PropColor, PropBgColor, PropBorderColor, PropImageResource]
  shown | ours || c_logsTexts /= 0 = show value
        | otherwise = show (Text.length value) <> " characters"

-- | Set a numeric property on a node. NaN must stay NaN, which tells the
-- platform to unset the property: 'realToFrac' turns it into -Infinity
-- where GHC doesn't optimise it away.
setNumProp :: Int32 -> NumProp -> Double -> IO ()
setNumProp nodeId prop value = do
  logChange ("setNumProp(node=" <> show nodeId <> ", " <> named prop <> "=" <> show value <> ")")
  c_setNumProp (Int32.toCInt nodeId) (code prop) (CDouble value)

-- | Set raw image data (PNG/JPEG bytes) on a node.
setImageData :: Int32 -> ByteString -> IO ()
setImageData nodeId imageBytes = do
  logChange ("setImageData(node=" <> show nodeId <> ", " <> show (BS.length imageBytes) <> " bytes)")
  BS.useAsCStringLen imageBytes $ \(ptr, len) ->
    c_setImageData (Int32.toCInt nodeId) (castPtr ptr) (fromMaybe 0 (Int.toCInt len))

-- | Register an event handler on a node. The @callbackId@ is looked up
-- in the 'RenderState' callback registry when the event fires.
setHandler :: Int32 -> EventType -> Int32 -> IO ()
setHandler nodeId eventType callbackId = do
  logChange ("setHandler(node=" <> show nodeId <> ", " <> named eventType <> ", callback=" <> show callbackId <> ")")
  c_setHandler (Int32.toCInt nodeId) (code eventType) (Int32.toCInt callbackId)

-- | Log a change to a view if someone asked for it. There are too many
-- changes to always log them.
logChange :: String -> IO ()
logChange change = when logsChanges (platformLog (Text.pack change))

-- | Get the name of a property or an event for the log, such as fontSize for
-- 'PropFontSize'.
named :: Show a => a -> String
named x = case dropWhile isLower (drop 1 (show x)) of
  c : cs -> toLower c : cs
  []     -> ""

logsChanges :: Bool
logsChanges = c_logsChanges /= 0

-- These aren't in IO because they don't change while the app runs.
foreign import ccall unsafe "ui_logs_changes" c_logsChanges :: CInt
foreign import ccall unsafe "ui_logs_texts"   c_logsTexts   :: CInt

-- | Insert a child node into a parent container at the given index.
addChild :: Int32 -> Int32 -> Int32 -> IO ()
addChild parentId childId index =
  c_addChild (Int32.toCInt parentId) (Int32.toCInt childId) (Int32.toCInt index)

-- | Remove a child node from a parent container.
removeChild :: Int32 -> Int32 -> IO ()
removeChild parentId childId =
  c_removeChild (Int32.toCInt parentId) (Int32.toCInt childId)

-- | Destroy a node and free its native resources.
destroyNode :: Int32 -> IO ()
destroyNode nodeId =
  c_destroyNode (Int32.toCInt nodeId)

-- | Set a node as the root of the display.
setRoot :: Int32 -> IO ()
setRoot nodeId =
  c_setRoot (Int32.toCInt nodeId)

-- | Clear all nodes (called before re-render).
clear :: IO ()
clear = c_clear

-- | Check if the platform uses dark colours. The app renders again when this
-- changes.
isDarkMode :: IO Bool
isDarkMode = (/= 0) <$> c_darkMode

-- | Check if the user wants a 24-hour clock. This is false if the platform
-- doesn't know.
is24HourClock :: IO Bool
is24HourClock = (/= 0) <$> c_clock24

-- | Copy text to the clipboard. If the system doesn't tell the user, we show a
-- short note.
copyToClipboard :: Text -> IO ()
copyToClipboard value = withText value c_copyText

-- | A type of files, such as @image\/png@, @image\/*@ or @*\/*@.
newtype MimeType = MimeType { unMimeType :: Text }
  deriving (Show, Eq)
  deriving newtype IsString

-- | Let the user pick a file. 'Hatter.Lifecycle.onFilePicked' gets a copy with the
-- purpose.
pickFile :: Text -> MimeType -> IO ()
pickFile purpose (MimeType mimeType) = withText purpose $ withText mimeType . c_pickFile

-- | Open a file of this app in another app. On phones and in browsers, the user
-- sees this name, not the one in the path.
openFile :: FilePath -> Text -> IO ()
openFile path name = withPath path $ \cpath -> withText name $ c_openFile cpath

-- | Let the user pick several files. We call 'Hatter.Lifecycle.onFilePicked' for
-- each file.
pickFiles :: Text -> MimeType -> IO ()
pickFiles purpose (MimeType mimeType) = withText purpose $ withText mimeType . c_pickFiles

-- | Let the user pick a picture. 'Hatter.Lifecycle.onPicturePicked' gets a square
-- PNG. We try the given sides in order until the PNG is small enough. If none is,
-- nothing happens. The limit is in bytes.
pickPicture :: [Int] -> Int -> IO ()
pickPicture sides limit =
  withArrayLen (map fromIntegral sides) $ \count ptr -> c_pickPicture ptr (fromIntegral count) (fromIntegral limit)

-- | Let the user save a file of this app under the suggested name. We delete the
-- original afterwards, even if the user cancels, because it may contain secrets.
saveFile :: FilePath -> Text -> MimeType -> IO ()
saveFile path name (MimeType mimeType) =
  withPath path $ \cpath ->
    withText name $ \cname ->
      withText mimeType $ c_saveFile cpath cname

-- | Get the width and height of a picture without decoding it. This applies the
-- rotation from the camera. Returns 'Nothing' if the platform can't show the file.
imageSize :: FilePath -> IO (Maybe (Int, Int))
imageSize path =
  withPath path $ \cpath ->
    alloca $ \pw -> alloca $ \ph -> do
      found <- c_imageSize cpath pw ph
      if found == 0 then pure Nothing
        else (\w h -> Just (fromIntegral w, fromIntegral h)) <$> peek pw <*> peek ph

-- | Take a picture with the camera app. 'Hatter.Lifecycle.onFilePicked' gets the
-- file with the purpose. Ask for the camera permission first, because some
-- platforms need it.
capturePicture :: Text -> IO ()
capturePicture purpose = withText purpose c_capturePicture

-- | Open a web or mail address in another app.
openUri :: Text -> IO ()
openUri uri = withText uri c_openUri

-- | Number of colours in the system theme (@UI_COLOR_COUNT@).
colorCount :: Int
colorCount = 10

-- | Number of text sizes in the system theme (@UI_FONT_COUNT@).
fontCount :: Int
fontCount = 6

-- | Get the ARGB colours of the system theme, indexed by @UI_COLOR_*@.
-- 'Nothing' without one.
systemColors :: IO (Maybe [Word32])
systemColors = filled colorCount c_systemColors

-- | Get the text sizes of the system theme, indexed by @UI_FONT_*@.
-- 'Nothing' without one.
systemFontSizes :: IO (Maybe [Double])
systemFontSizes = fmap (map realToFrac) <$> filled fontCount c_systemFonts

-- | Read the values a bridge call fills, or 'Nothing' if it doesn't.
filled :: Storable a => Int -> (Ptr a -> IO CInt) -> IO (Maybe [a])
filled count fill =
  allocaArray count $ \ptr -> do
    done <- fill ptr
    if done == 0 then pure Nothing else Just <$> peekArray count ptr
