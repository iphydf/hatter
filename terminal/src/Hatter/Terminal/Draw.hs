{-# LANGUAGE ImportQualifiedPost #-}
{-# LANGUAGE LambdaCase          #-}
{-# LANGUAGE OverloadedStrings   #-}
-- | Paints a laid out frame into character cells, and those into an image
-- for vty. Pictures are drawn with half blocks, two pixels to a cell.
module Hatter.Terminal.Draw
  ( Colours (..)
  , coloursFor
  , Pictures
  , newPictures
  , paint
  ) where

import Codec.Picture (Image, PixelRGBA8 (..), pixelAt)
import Control.Exception (evaluate)
import Control.Monad (foldM_, forM_, when)
import Data.ByteString (ByteString)
import Data.IORef (IORef, newIORef, readIORef, writeIORef)
import Data.List (groupBy)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Vector qualified as V
import Data.Vector.Mutable qualified as MV
import Data.Word (Word8)
import Graphics.Vty qualified as Vty
import Hatter.Widget (Color (..), ImageSource (..), ScaleType (..))
import System.FilePath (takeFileName)

import Hatter.Terminal.Layout
import Hatter.Terminal.Picture

-- | What the terminal shows where the app doesn't say.
data Colours = Colours
  { coloursText       :: Color
  , coloursBackground :: Color
  , coloursMode       :: Vty.ColorMode
  } deriving (Eq, Show)

coloursFor :: Bool -> Vty.ColorMode -> Colours
coloursFor dark
  | dark = Colours (Color 0xe2 0xe2 0xe9 0xff) (Color 0x11 0x13 0x18 0xff)
  | otherwise = Colours (Color 0x1a 0x1c 0x20 0xff) (Color 0xf9 0xf9 0xff 0xff)

data Cell = Cell
  { cellText   :: !Text
    -- ^ A character and the marks on it.
  , cellWidth  :: !Int
    -- ^ Number of columns. This is 0 for the right half of a wide character.
  , cellFg     :: !Color
  , cellBg     :: !Color
  , cellBold   :: !Bool
  , cellDim    :: !Bool
  , cellUnder  :: !Bool
  , cellItalic :: !Bool
  , cellFocus  :: !Bool
  } deriving (Eq)

-- | Pictures decoded and scaled to a size in pixels, as they are shown.
newtype Pictures = Pictures (IORef (Map (Either FilePath ByteString, Int, Int, Int) (Maybe (Image PixelRGBA8))))

newPictures :: IO Pictures
newPictures = Pictures <$> newIORef Map.empty

paint :: Colours -> Pictures -> Two Int -> [Op] -> IO Vty.Image
paint colours pictures (Two width height) ops = do
  let blank = Cell " " 1 (coloursText colours) (coloursBackground colours) False False False False False
  canvas <- MV.replicate (width * height) blank
  let at x y = y * width + x
      onCanvas x y = x >= 0 && y >= 0 && x < width && y < height
      cells (Rect (Two rx ry) (Two rw rh)) =
        [ (x, y) | y <- [max 0 ry .. min height (ry + rh) - 1], x <- [max 0 rx .. min width (rx + rw) - 1] ]
      modify x y f = when (onCanvas x y) (MV.modify canvas f (at x y))
      write x0 y t look = foldM_ put x0 (Text.groupBy (\_ c -> charWidth c == 0) (drawable t))
        where
          put x marked = do
            let w = textWidth marked
            when (w > 0) $ modify x y $ \c -> c
              { cellText = marked, cellWidth = w
              , cellFg = maybe (coloursText colours) (`blend` cellBg c) (lookColor look)
              , cellBold = lookBold look, cellDim = lookDim look, cellUnder = lookUnderline look
              , cellItalic = lookItalic look }
            when (w == 2) $ modify (x + 1) y $ \c -> c { cellText = "", cellWidth = 0 }
            pure (x + w)
  forM_ ops $ \case
    Fill rect colour -> forM_ (cells rect) $ \(x, y) -> modify x y $ \c ->
      if colorAlpha colour == 0xff
        then blank { cellBg = colour }
        else c { cellFg = blend colour (cellFg c), cellBg = blend colour (cellBg c) }
    Write x y t look -> write x y t look
    Picture (Rect (Two left top) (Two w rows)) clip source scaleType corners -> do
      let h = rows * 2
      picture pictures source scaleType w h >>= \case
        Just shown -> forM_ (cells clip) $ \(x, y) -> do
          let pixel half
                | cut corners w h px py = Color 0 0 0 0
                | PixelRGBA8 r g b a <- pixelAt shown px py = Color r g b a
                where
                  px = x - left
                  py = (y - top) * 2 + half
          modify x y $ \c ->
            let bg = blend (pixel 1) (cellBg c)
            in c { cellText = "\x2580", cellWidth = 1, cellFg = blend (pixel 0) bg, cellBg = bg
                 , cellBold = False, cellDim = False, cellUnder = False, cellItalic = False }
        Nothing -> do
          let name = case source of
                ImageFile path -> Text.pack (takeFileName path)
                _              -> "picture"
              Rect (Two x y) (Two room _) = clip
          write x y (fitWidth room name) plain { lookDim = True }
    Highlight rect -> forM_ (cells rect) $ \(x, y) -> modify x y $ \c ->
      c { cellBg = blend (coloursText colours) { colorAlpha = 0x40 } (cellBg c), cellFocus = True }
  frozen <- V.freeze canvas
  pure $ Vty.vertCat
    [ Vty.horizCat (map run' (groupBy sameLook (whole (V.toList (V.slice (y * width) width frozen)))))
    | y <- [0 .. height - 1] ]
  where
    sameLook a b = cellFg a == cellFg b && cellBg a == cellBg b && cellBold a == cellBold b
      && cellDim a == cellDim b && cellUnder a == cellUnder b && cellItalic a == cellItalic b && cellFocus a == cellFocus b
    run' cs@(c : _) = Vty.text' (attr c) (foldMap cellText cs)
    run' [] = Vty.emptyImage
    attr c = foldr ($) Vty.defAttr
      [ (`Vty.withForeColor` rgb (cellFg c))
      , (`Vty.withBackColor` rgb (cellBg c))
      , if cellBold c then (`Vty.withStyle` Vty.bold) else id
      , if cellDim c then (`Vty.withStyle` Vty.dim) else id
      , if cellUnder c then (`Vty.withStyle` Vty.underline) else id
      , if cellItalic c then (`Vty.withStyle` Vty.italic) else id
      , if turned c then (`Vty.withStyle` Vty.reverseVideo) else id ]
    rgb (Color r g b _) = Vty.linearColor r g b
    -- Vty ignores our colours if there are only 16. With 256 colours, all dark ones
    -- look the same.
    turned c = case coloursMode colours of
      Vty.FullColor     -> False
      Vty.ColorMode240 _ -> cellFocus c
      _                 -> cellFocus c /= (distance (cellBg c) (coloursText colours) < distance (cellBg c) (coloursBackground colours))

-- | If something covers half of a wide character, replace the other half with a
-- space. Otherwise, the rest of the row would move.
whole :: [Cell] -> [Cell]
whole = \case
  left : right : cs | cellWidth left == 2, cellWidth right == 0 -> left : whole cs
  c : cs -> (if cellWidth c == 1 then c else c { cellText = " " }) : whole cs
  [] -> []

-- | Check if a pixel is outside the rounded corners.
cut :: (Double, Double) -> Int -> Int -> Int -> Int -> Bool
cut (rx0, ry0) w h x y = rx > 0 && ry > 0 && (corner rx w x / rx) ^ (2 :: Int) + (corner ry h y / ry) ^ (2 :: Int) > 1
  where
    rx = min rx0 (fromIntegral w / 2)
    ry = min ry0 (fromIntegral h / 2)
    -- How far into a corner's curve, along one side.
    corner r size at = maximum [0, r - (fromIntegral at + 0.5), fromIntegral at + 0.5 - (fromIntegral size - r)]

distance :: Color -> Color -> Int
distance (Color r g b _) (Color r' g' b' _) = sum [ abs (fromIntegral x - fromIntegral y) | (x, y) <- [(r, r'), (g, g'), (b, b')] ]

-- | A colour over another.
blend :: Color -> Color -> Color
blend (Color r g b a) (Color r' g' b' _) = Color (mix r r') (mix g g') (mix b b') 0xff
  where
    mix :: Word8 -> Word8 -> Word8
    mix x y = fromIntegral ((fromIntegral x * alpha + fromIntegral y * (255 - alpha)) `div` 255 :: Int)
    alpha = fromIntegral a :: Int

picture :: Pictures -> ImageSource -> ScaleType -> Int -> Int -> IO (Maybe (Image PixelRGBA8))
picture (Pictures cache) source scaleType w h
  | w <= 0 || h <= 0 = pure Nothing
  | otherwise = case source of
      ImageFile path -> cached (Left path) (readPicture path)
      ImageData bytes -> cached (Right bytes) (decode bytes)
      _ -> pure Nothing
  where
    cached key load = do
      let k = (key, kind, w, h)
          kind = case scaleType of
            ScaleFit  -> 0
            ScaleFill -> 1
            ScaleNone -> 2 :: Int
      known <- readIORef cache
      case Map.lookup k known of
        Just shown -> pure shown
        Nothing -> do
          shown <- traverse (evaluate . scaled scaleType w h) =<< load
          -- Forget them all now and then, rather than keep every size shown.
          shown <$ writeIORef cache (Map.insert k shown (if Map.size known > 256 then Map.empty else known))
