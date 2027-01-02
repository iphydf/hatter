{-# LANGUAGE OverloadedStrings #-}
-- | A 'WidgetStyle' on a native node, for rendering and for animation
-- frames.
module Hatter.Style
  ( NodeStyle(nsNode)
  , newNodeStyle
  , setWidgetStyle
  , setFrameStyle
  , unset
  )
where

import Control.Applicative ((<|>))
import Control.Monad (unless, when)
import Data.Bifunctor (first, second)
import Data.IORef (IORef, newIORef, readIORef, writeIORef)
import Data.Int (Int32)
import Data.Maybe (fromMaybe, isNothing)
import Hatter.Node (over)
import Hatter.UIBridge (NumProp(..), StrProp(..), code, unlimited)
import Hatter.UIBridge qualified as Bridge
import Hatter.Widget
  ( Corners(..)
  , WidgetStyle(..)
  , colorToHex
  , defaultStyle
  , sameRadius
  )

-- | The style of a native node. The widgets set the first layer, and an
-- animation lays its frames over that.
data NodeStyle = NodeStyle
  { nsNode   :: !Int32
  , nsLayers :: !(IORef (WidgetStyle, Maybe WidgetStyle))
  }

-- | Get the style of a new node.
newNodeStyle :: Int32 -> IO NodeStyle
newNodeStyle nodeId = NodeStyle nodeId <$> newIORef (defaultStyle, Nothing)

-- | Set the style that the widgets give a node.
setWidgetStyle :: NodeStyle -> WidgetStyle -> IO ()
setWidgetStyle style = setLayers style . first . const

-- | Set the style that an animation gives a node now.
setFrameStyle :: NodeStyle -> WidgetStyle -> IO ()
setFrameStyle style = setLayers style . second . const . Just

setLayers :: NodeStyle -> ((WidgetStyle, Maybe WidgetStyle) -> (WidgetStyle, Maybe WidgetStyle)) -> IO ()
setLayers style change = do
  old <- readIORef (nsLayers style)
  let new = change old
  unless (old == new) $ do
    setStyle (nsNode style) (visible old) (visible new)
    writeIORef (nsLayers style) new
  where visible (widgets, frame) = maybe widgets (`over` widgets) frame

-- | Change the style of a node. We only set the fields that differ. If a field is
-- gone, we go back to the default.
setStyle :: Int32 -> WidgetStyle -> WidgetStyle -> IO ()
setStyle nodeId old new = do
  field wsPadding $ number PropPadding . fromMaybe 0
  -- 'PropPadding' also sets the top and the bottom.
  field (\s -> (wsPadding s, wsPaddingY s)) $ \(padding, paddingY) -> number PropPaddingY (fromMaybe 0 (paddingY <|> padding))
  field wsTextAlign $ number PropGravity . maybe 0 code
  field wsWidth $ number PropWidth . fromMaybe unset
  field wsHeight $ number PropHeight . fromMaybe unset
  field wsWeight $ number PropWeight . fromMaybe unset
  field wsAlignSelf $ number PropAlignSelf . maybe unset code
  field wsMargin $ number PropMargin . fromMaybe unset
  field wsMaxWidth $ number PropMaxWidth . fromMaybe unlimited
  field wsMaxLines $ number PropMaxLines . maybe unlimited fromIntegral
  field wsTranslateX $ number PropTranslateX . fromMaybe 0
  field wsTranslateY $ number PropTranslateY . fromMaybe 0
  -- An empty colour brings back the default background, such as that of a
  -- button.
  field wsBackgroundColor $ text PropBgColor . maybe "" colorToHex
  field wsBorderColor $ text PropBorderColor . maybe "" colorToHex
  field wsCorners $ \corners -> do
    -- With the same radius all round, the corners also cut what's on the node.
    let uniform = sameRadius =<< corners
        each = if isNothing uniform then corners else Nothing
    number PropCornerRadius (fromMaybe 0 uniform)
    number PropCornerTopLeft (maybe unset cornerTopLeft each)
    number PropCornerTopRight (maybe unset cornerTopRight each)
    number PropCornerBottomRight (maybe unset cornerBottomRight each)
    number PropCornerBottomLeft (maybe unset cornerBottomLeft each)
  -- Android can't go back to the default. The renderer makes a new node then.
  field wsTouchPassthrough $ mapM_ (number PropTouchPassthrough . code)
  where
    field :: Eq a => (WidgetStyle -> a) -> (a -> IO ()) -> IO ()
    field get set = when (get old /= get new) $ set (get new)
    number = Bridge.setNumProp nodeId
    text = Bridge.setStrProp nodeId

-- | NaN, which tells a platform to go back to what it had without a value.
unset :: Double
unset = 0 / 0
