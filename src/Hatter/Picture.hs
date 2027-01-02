{-# LANGUAGE ForeignFunctionInterface #-}
{-# LANGUAGE LambdaCase #-}
-- | Picture files read and written again, from any thread.  Without a
-- platform's implementation, no picture is read.
module Hatter.Picture
  ( picturePixels
  , PictureKind (..)
  , Shrink (..)
  , shrinkPicture
  ) where

import Data.ByteString (ByteString)
import Data.ByteString.Unsafe qualified as BS
import Data.Int (Int32)
import Data.Word (Word8)
import Foreign.C.String (CString)
import Foreign.C.Types (CInt(..))
import Foreign.Marshal.Alloc (alloca)
import Foreign.Ptr (Ptr, castPtr, nullPtr)
import Foreign.Storable (peek)
import Hatter.Marshal (withPath)

foreign import ccall "picture_pixels" c_pixels :: CString -> Int32 -> Ptr Int32 -> Ptr Int32 -> IO (Ptr Word8)
foreign import ccall "picture_shrink" c_shrink :: CString -> CString -> CInt -> IO CInt

-- | What a shrunk picture was written as.
data PictureKind = Jpeg | Png
  deriving (Show, Eq)

-- | Configuration for 'shrinkPicture'.
data Shrink = Shrink
  { shrinkFrom :: FilePath
  , shrinkTo   :: FilePath
  , shrinkSide :: Int
    -- ^ The maximum width and height in pixels.
  } deriving (Show, Eq)

-- | Write a smaller copy of a picture. We apply the rotation from the camera and
-- drop all metadata, such as the location. Returns 'Nothing' if the platform can't
-- read the file.
shrinkPicture :: Shrink -> IO (Maybe PictureKind)
shrinkPicture config =
  withPath (shrinkFrom config) $ \cpath -> withPath (shrinkTo config) $ \cout ->
    c_shrink cpath cout (fromIntegral (shrinkSide config)) >>= \case
      1 -> pure (Just Jpeg)
      2 -> pure (Just Png)
      _ -> pure Nothing

-- | Width, height and RGBA pixels, row by row and not premultiplied, of a
-- picture turned the way its camera says, halved until it has at most so
-- many pixels, if the file is one.
picturePixels :: FilePath -> Int -> IO (Maybe (Int, Int, ByteString))
picturePixels path most =
  withPath path $ \cpath -> alloca $ \pw -> alloca $ \ph -> do
    pixels <- c_pixels cpath (fromIntegral most) pw ph
    if pixels == nullPtr
      then pure Nothing
      else do
        w <- fromIntegral <$> peek pw
        h <- fromIntegral <$> peek ph
        bytes <- BS.unsafePackMallocCStringLen (castPtr pixels, w * h * 4)
        pure (Just (w, h, bytes))
