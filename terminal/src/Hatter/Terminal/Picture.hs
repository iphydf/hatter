{-# LANGUAGE ImportQualifiedPost #-}
{-# LANGUAGE ScopedTypeVariables #-}
-- | Picture files, with JuicyPixels. We ignore how the camera was turned.
module Hatter.Terminal.Picture
  ( pictureSize
  , readPicture
  , decode
  , scaled
  , halved
  , shrunk
  , squared
  ) where

import Codec.Compression.Zlib qualified as Zlib
import Codec.Picture (DynamicImage (..), Image (..), PixelRGBA8 (..), convertRGBA8, decodeBitmap, decodeGif,
                      decodeJpeg, decodePng, encodePng, generateImage, pixelAt, saveJpgImage, savePngImage)
import Codec.Picture.Jpg.Internal.Types qualified as Jpg
import Codec.Picture.Png.Internal.Type qualified as Png
import Codec.Picture.Types (dropAlphaLayer)
import Control.Exception (SomeException, evaluate, try)
import Control.Monad (guard)
import Data.Binary (Binary, decodeOrFail)
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.ByteString.Lazy qualified as LBS
import Data.Maybe (listToMaybe)
import Data.Vector.Storable qualified as SV
import Foreign.C.Types (CInt)
import Hatter.Widget (ScaleType (..))

-- | Get the size of a PNG, JPEG, GIF or BMP without decoding it.
pictureSize :: FilePath -> IO (Maybe (Int, Int))
pictureSize path = orNothing (fmap headerSize . header <$> BS.readFile path)

readPicture :: FilePath -> IO (Maybe (Image PixelRGBA8))
readPicture path = orNothing (BS.readFile path >>= decode)

-- | Decode a picture, unless that could use all the memory. A file of a few
-- kilobytes can claim to have billions of pixels.
decode :: ByteString -> IO (Maybe (Image PixelRGBA8))
decode bytes = orNothing . pure $ do
  found <- header bytes
  guard (headerBytes found <= mostBytes)
  image <- either (const Nothing) (Just . convertRGBA8) (headerImage found)
  imageData image `seq` Just image

orNothing :: IO (Maybe a) -> IO (Maybe a)
orNothing act = either (\(_ :: SomeException) -> Nothing) id <$> try (act >>= evaluate)

-- | Enough for a hundred megapixels.
mostBytes :: Num a => a
mostBytes = 400000000

data Header = Header
  { headerSize  :: (Int, Int)
  , headerBytes :: Integer
    -- ^ How much memory the decoder needs at least.
  , headerImage :: Either String DynamicImage
  }

-- | Read the header in the same way as the decoder for the format. We don't try
-- other decoders, because they could find another picture in the same bytes.
header :: ByteString -> Maybe Header
header b = case BS.unpack (BS.take 2 b) of
  [0x89, 0x50] -> do
    png <- parsed
    let inflated = Zlib.decompress (LBS.concat (Png.chunksWithSig png Png.iDATSignature))
    sized (Png.width (Png.header png)) (Png.height (Png.header png))
      (toInteger (LBS.length (LBS.take (mostBytes + 1) inflated))) (decodePng b)
  [0xff, 0xd8] -> do
    frames <- (\jpeg -> [ frame | Jpg.JpgScans _ frame <- Jpg.jpgFrame jpeg ]) <$> parsed
    first <- listToMaybe frames
    let bytes f = 4 * toInteger (Jpg.jpgWidth f) * toInteger (Jpg.jpgHeight f)
    sized (Jpg.jpgWidth first) (Jpg.jpgHeight first) (sum (map bytes frames)) (decodeJpeg b)
  [0x47, 0x49] -> gif (13 + if byte 10 >= 0x80 then 3 * 2 ^ (byte 10 `mod` 8 + 1) else 0)
  [0x42, 0x4d] -> sized (signed (little 18 4)) (abs (signed (little 22 4))) 0 (decodeBitmap b)
  _ -> Nothing
  where
    sized :: Integral a => a -> a -> Integer -> Either String DynamicImage -> Maybe Header
    sized w h bytes image =
      Header (fromIntegral w, fromIntegral h) (max bytes (4 * toInteger w * toInteger h)) image <$ guard (w > 0 && h > 0)
    parsed :: Binary a => Maybe a
    parsed = either (const Nothing) (\(_, _, found) -> Just found) (decodeOrFail (LBS.fromStrict b))
    byte at = if at < BS.length b then fromIntegral (BS.index b at) else 0 :: Int
    little at n = foldr (\i v -> v * 256 + byte (at + i)) 0 [0 .. n - 1]
    signed v = if v >= 2 ^ (31 :: Int) then v - 2 ^ (32 :: Int) else v
    -- The first picture can be larger than the screen size in the header. Skip
    -- the blocks before it.
    gif at
      | byte at == 0x2c = sized (little (at + 5) 2) (little (at + 7) 2) 0 (decodeGif b)
      | byte at /= 0x21 || byte (at + 2) == 0 = Nothing
      | byte (at + 1) == 0xf9 = gif (at + 8)
      | otherwise = gif (blocks (at + 2))
    blocks at = if byte at == 0 then at + 1 else blocks (at + 1 + byte at)

-- | Scale a picture. Pixels outside of the picture are transparent. Each new
-- pixel is the mean of 16 old ones.
scaled :: ScaleType -> Int -> Int -> Image PixelRGBA8 -> Image PixelRGBA8
scaled = sampled 4

-- | Scale a picture that others get. This is slower than 'scaled', because we use
-- all of the old pixels.
smooth :: Int -> Int -> Image PixelRGBA8 -> Image PixelRGBA8
smooth w h image = sampled (max 4 (min (covers w imageWidth) (covers h imageHeight))) ScaleFill w h image
  where covers size of' = of' image `div` size + 1

-- | The first argument is the number of old pixels in each direction.
sampled :: Int -> ScaleType -> Int -> Int -> Image PixelRGBA8 -> Image PixelRGBA8
sampled points scaleType w h image = generateImage pixel w h
  where
    sw = fromIntegral (imageWidth image) :: Double
    sh = fromIntegral (imageHeight image)
    factor = case scaleType of
      ScaleFill -> max (fromIntegral w / sw) (fromIntegral h / sh)
      ScaleFit  -> min (fromIntegral w / sw) (fromIntegral h / sh)
      ScaleNone -> 1
    from size covered at = (fromIntegral at - (fromIntegral size - covered * factor) / 2) / factor
    spread = [ (fromIntegral i + 0.5) / fromIntegral points / factor | i <- [0 .. points - 1] ]
    pixel x y
      | sx < 0 || sy < 0 || sx >= sw || sy >= sh = PixelRGBA8 0 0 0 0
      | otherwise = PixelRGBA8 (mean (\(PixelRGBA8 r _ _ _) -> r)) (mean (\(PixelRGBA8 _ g _ _) -> g))
                               (mean (\(PixelRGBA8 _ _ b _) -> b)) (mean (\(PixelRGBA8 _ _ _ a) -> a))
      where
        sx = from w sw x
        sy = from h sh y
        mean channel = fromIntegral (sum (map (fromIntegral . channel) samples) `div` (points * points) :: Int)
        samples = [ pixelAt image (min (imageWidth image - 1) (floor (sx + dx))) (min (imageHeight image - 1) (floor (sy + dy)))
                  | dx <- spread, dy <- spread ]

-- | Halve a picture until it has at most this many pixels.
halved :: Int -> Image PixelRGBA8 -> Image PixelRGBA8
halved most image
  | w * h > most, w > 1, h > 1 = halved most (scaled ScaleFill (w `div` 2) (h `div` 2) image)
  | otherwise = image
  where
    w = imageWidth image
    h = imageHeight image

-- | Writes a picture again, no longer than so many pixels: 1 as JPEG, 2 as
-- PNG (if it has see-through pixels).
shrunk :: FilePath -> Int -> Image PixelRGBA8 -> IO CInt
shrunk out longest image
  | SV.any (< 255) (SV.ifilter (\i _ -> i `mod` 4 == 3) (imageData small)) = 2 <$ savePngImage out (ImageRGBA8 small)
  | otherwise = 1 <$ saveJpgImage 90 out (ImageRGB8 (dropAlphaLayer small))
  where
    factor = min 1 (fromIntegral longest / fromIntegral (max (imageWidth image) (imageHeight image))) :: Double
    side n = max 1 (round (fromIntegral n * factor))
    small = smooth (side (imageWidth image)) (side (imageHeight image)) image

-- | A picture cut to a square, as a PNG of the first side with at most so
-- many bytes.
squared :: [Int] -> Int -> Image PixelRGBA8 -> Maybe ByteString
squared sides limit image = listToMaybe
  [ png | side <- sides, let png = LBS.toStrict (encodePng (smooth side side image)), BS.length png <= limit ]
