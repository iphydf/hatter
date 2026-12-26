{-# LANGUAGE DeriveFoldable      #-}
{-# LANGUAGE DeriveFunctor       #-}
{-# LANGUAGE DerivingStrategies  #-}
{-# LANGUAGE DerivingVia         #-}
{-# LANGUAGE ImportQualifiedPost #-}
{-# LANGUAGE LambdaCase          #-}
{-# LANGUAGE OverloadedStrings   #-}
-- | Lays out a widget tree in character cells, the way Android lays out its
-- views: columns and rows measure their children in turn, weights share
-- what is left, and stacks put their children over each other.
module Hatter.Terminal.Layout
  ( Scale (..)
  , defaultScale
  , widthOfColumns
  , Path
  , Two (..)
  , Rect (..)
  , inside
  , within
  , isEmpty
  , Scroll (..)
  , Inputs (..)
  , Look (..)
  , plain
  , Op (..)
  , Target (..)
  , Focusable (..)
  , Viewport (..)
  , Frame (..)
  , layout
  , textWidth
  , charWidth
  , drawable
  , fitWidth
  , breakLines
  , cursorAt
  ) where

import Control.Applicative ((<|>))
import Data.Char (isAlpha, isMark)
import Data.IntMap.Strict (IntMap)
import Data.IntMap.Strict qualified as IntMap
import Data.List (mapAccumL, sortOn)
import Data.Maybe (fromMaybe, isJust, isNothing, maybeToList)
import Data.Monoid (Ap (..))
import Data.Text (Text)
import Data.Text qualified as Text
import Graphics.Text.Width (safeWcwidth)
import Hatter.Action (Action, OnChange, OnScroll)
import Hatter.Node (Node (..), over, unwrap)
import Hatter.Widget

-- | Density-independent pixels per character cell.
data Scale = Scale
  { scaleColumn :: Double
  , scaleRow    :: Double
  } deriving (Eq, Show)

-- | A phone's 360dp come out as 45 columns. A row takes three columns' dp,
-- more than it is tall, so screens made for phones aren't spread out.
defaultScale :: Scale
defaultScale = Scale 8 24

-- | Get the width of a number of columns.
widthOfColumns :: Int -> Double
widthOfColumns n = fromIntegral n * scaleColumn defaultScale

-- | Where a widget is in the tree: the positions, or keys, of the children
-- leading to it, innermost first.
type Path = [Int]

-- | Something for both directions, such as a size.
data Two a = Two { wide :: !a, high :: !a }
  deriving stock (Eq, Show, Functor, Foldable)
  deriving Num via Ap Two a

instance Applicative Two where
  pure a = Two a a
  Two f g <*> Two a b = Two (f a) (g b)

data Axis = Vertical | Horizontal
  deriving (Eq, Show)

along, across :: Axis -> Two a -> a
along Vertical = high
along Horizontal = wide
across Vertical = wide
across Horizontal = high

-- | Create a 'Two' from the values along and across an axis.
turned :: Axis -> a -> a -> Two a
turned Vertical a b = Two b a
turned Horizontal a b = Two a b

data Rect = Rect
  { rectAt   :: !(Two Int)
  , rectSize :: !(Two Int)
  } deriving (Eq, Show)

inside :: Int -> Int -> Rect -> Bool
inside x y = within (Rect (Two x y) 1)

overlap :: Rect -> Rect -> Rect
overlap (Rect a s) (Rect b t) = Rect at (max 0 <$> liftA2 min (a + s) (b + t) - at)
  where at = liftA2 max a b

within :: Rect -> Rect -> Bool
within (Rect a s) (Rect b t) = and (liftA2 (>=) a b) && and (liftA2 (<=) (a + s) (b + t))

isEmpty :: Rect -> Bool
isEmpty = any (<= 0) . rectSize

-- | The scroll position of a column or row.
data Scroll
  = At !Int
    -- ^ The offset in cells. We limit this to the size of the content.
  | Held !(IntMap Int)
    -- ^ Keep the visible items in place when others come and go. This maps the
    -- first cell of an item to its key. We count cells from the end of the view
    -- if the column keeps to its end.
  deriving (Eq, Show)

-- | What the layout needs from the terminal besides the widgets.
data Inputs = Inputs
  { inScale  :: Scale
  , inSize   :: Two Int
  , inScroll :: Path -> Maybe Scroll
  , inGlyph  :: ResourceName -> Maybe Text
    -- ^ What to show for an image resource, like an icon.
  }

data Look = Look
  { lookColor     :: Maybe Color
  , lookBold      :: Bool
  , lookDim       :: Bool
  , lookUnderline :: Bool
  , lookItalic    :: Bool
  } deriving (Eq, Show)

plain :: Look
plain = Look Nothing False False False False

-- | Drawing, in order, each cut to what can be seen.
data Op
  = Fill Rect Color
  | Write Int Int Text Look
    -- ^ One line of text at a column and row.
  | Picture Rect Rect ImageSource ScaleType (Double, Double)
    -- ^ Where the picture is, the part of it that can be seen, and how
    -- round its corners are in its own pixels, two to a cell's height.
  | Highlight Rect
  deriving (Eq, Show)

data Target
  = Tap (Maybe Action) (Maybe Action)
    -- ^ Tapping, holding.
  | Input OnChange TextInputConfig
  deriving (Eq, Show)

data Focusable = Focusable
  { focusPath      :: Path
  , focusVisible   :: Rect
    -- ^ The part that can be clicked.
  , focusTarget    :: Target
  , focusScrollers :: [(Path, Int, Int)]
    -- ^ All scrolling columns and rows around this. The innermost is first. We store
    -- the first cell of this widget in the content and the number of cells.
  } deriving (Eq, Show)

data Viewport = Viewport
  { viewPath     :: Path
  , viewVisible  :: Rect
    -- ^ The part that can be clicked. It is empty if something else covers this.
  , viewShown    :: Int
    -- ^ How many cells of the content are visible.
  , viewContent  :: Int
  , viewOffset   :: Int
  , viewHeld     :: Maybe Scroll
    -- ^ Position to keep. This is 'Nothing' if new lists start here.
  , viewScrolled :: Maybe (Maybe OnScroll, Jump)
    -- ^ The callback and jump of a list.
  , viewItems    :: [Int]
    -- ^ Its items' keys.
  } deriving (Eq, Show)

data Frame = Frame
  { frameOps       :: [Op]
  , frameFocus     :: [Focusable]
    -- ^ In order, without those something else covers.
  , frameViewports :: [Viewport]
  , frameCursor    :: Maybe (Int, Int)
  } deriving (Eq, Show)

-- | Lay out a widget. We measure it once, and can then draw it with the focus on
-- different widgets. The number is the position of the cursor in a text.
layout :: Inputs -> Widget -> Maybe (Path, Int) -> Frame
layout inputs widget = \focus ->
  let out = boxPaint box (Ctx screen Nothing Nothing [] focus) screen
  in Frame (run (outOps out)) (run (outFocus out)) (run (outViews out)) (outCursor out)
  where
    screen = Rect 0 (inSize inputs)
    box = lay inputs [] (Exactly <$> inSize inputs) widget

-- Measuring, like Android's measure specs.

data Size = Exactly !Int | AtMost !Int | Unbounded
  deriving (Eq, Show)

resolve :: Size -> Int -> Int
resolve (Exactly s) _ = s
resolve (AtMost s) c  = min s c
resolve Unbounded c   = c

shrink :: Int -> Size -> Size
shrink n = \case
  Exactly s -> Exactly (max 0 (s - n))
  AtMost s  -> AtMost (max 0 (s - n))
  Unbounded -> Unbounded

limit :: Int -> Size -> Size
limit n = \case
  Exactly s -> Exactly (min n s)
  AtMost s  -> AtMost (min n s)
  Unbounded -> AtMost n

bound :: Size -> Maybe Int
bound = \case
  Exactly s -> Just s
  AtMost s  -> Just s
  Unbounded -> Nothing

columns :: Scale -> Double -> Int
columns scale dp = round (dp / scaleColumn scale)

rows :: Scale -> Double -> Int
rows scale dp = round (dp / scaleRow scale)

-- | Margins, and padding on a background, only take a row once they are as tall as one.
spacing :: Scale -> Double -> Int
spacing scale dp = floor (dp / scaleRow scale)

-- | How a child wants to be sized along one axis.
data Want = Match | Wrap | Fixed !Int
  deriving (Eq, Show)

childSize :: Size -> Int -> Want -> Size
childSize parent used = \case
  Fixed n -> Exactly n
  Match   -> shrink used parent
  Wrap    -> case shrink used parent of
    Exactly s -> AtMost s
    other     -> other

data Child = Child
  { childPath   :: Path
  , childWidget :: Widget
  , childWant   :: Two Want
  , childWeight :: Maybe Double
  , childAlign  :: Maybe SelfAlignment
  , childMargin :: Two Int
    -- ^ On each side.
  }

-- | Get the children of a column, a row or a stack, which has no axis. By
-- default, they fill columns and stacks, but not rows.
children :: Inputs -> Path -> Maybe Axis -> [LayoutItem] -> [Child]
children inputs path axis items = [ child (resolveKeyAtIndex i li) (liWidget li) | (i, li) <- zip [0 ..] items ]
  where
    scale = inScale inputs
    child key widget = Child
      { childPath = key : path
      , childWidget = widget
      , childWant = fromMaybe <$> maybe pure (`turned` Wrap) axis filling
          <*> Two (Fixed . gap <$> wsWidth style) (Fixed . rows scale <$> wsHeight style)
      , childWeight = axis *> wsWeight style
      , childAlign = wsAlignSelf style
      , childMargin = Two (maybe 0 (columns scale) (wsMargin style)) (maybe 0 (spacing scale) (wsMargin style))
      }
      where
        style = finalStyle (unwrap widget)
        filling
          | maybe (axis /= Just Horizontal) (== SelfStretch) (wsAlignSelf style) = Match
          | otherwise = Wrap
    -- Small gaps still part what's beside them.
    gap dp = if dp > 0 then max 1 (columns scale dp) else 0

-- | Now that we know the size of the parent, lay out a child again if it fills
-- that.
stretch :: Inputs -> Two Int -> Child -> Box -> Box
stretch inputs parent c box
  | size == boxSize box = box
  | otherwise = lay inputs (childPath c) (Exactly <$> size) (childWidget c)
  where
    size = filled <$> childWant c <*> parent - 2 * childMargin c <*> boxSize box
    filled want room own = if want == Match then max 0 room else own

-- | Get the position of a child in its parent along one axis.
place :: Maybe SelfAlignment -> Int -> Int -> Int -> Int
place align parent size margin = case align of
  Just SelfCenter -> (parent - size) `div` 2
  Just SelfEnd    -> parent - size - margin
  _               -> margin

-- Drawing.

-- | Lists to append to cheaply.
newtype Bag a = Bag ([a] -> [a])

instance Semigroup (Bag a) where
  Bag a <> Bag b = Bag (a . b)

instance Monoid (Bag a) where
  mempty = Bag id

one :: a -> Bag a
one x = Bag (x :)

run :: Bag a -> [a]
run (Bag f) = f []

data Out = Out
  { outOps    :: Bag Op
  , outFocus  :: Bag Focusable
  , outViews  :: Bag Viewport
  , outCursor :: Maybe (Int, Int)
  , outCovers :: Bag Rect
    -- ^ What it hides of what's under it.
  }

instance Semigroup Out where
  Out a b c d e <> Out a' b' c' d' e' = Out (a <> a') (b <> b') (c <> c') (d <|> d') (e <> e')

instance Monoid Out where
  mempty = Out mempty mempty mempty Nothing mempty

op :: Op -> Out
op o = mempty { outOps = one o }

data Ctx = Ctx
  { ctxClip      :: Rect
  , ctxTap       :: Maybe Action
    -- ^ The closest handler around this for taps.
  , ctxHold      :: Maybe Action
    -- ^ The same for long presses.
  , ctxScrollers :: [(Path, Axis, Int)]
    -- ^ All scrolling columns and rows around this. The innermost is first. The
    -- number is the first cell of the content.
  , ctxFocus     :: Maybe (Path, Int)
    -- ^ The focused widget and the cursor position in the text.
  }

-- | A widget measured: its size, and how to draw it in a place of that size.
data Box = Box
  { boxSize  :: !(Two Int)
  , boxPaint :: Ctx -> Rect -> Out
  }

-- | Get the style of a node at the end of its animation, because we don't draw
-- any frames.
finalStyle :: Node -> WidgetStyle
finalStyle node = case reverse (sortOn kfAt (foldMap (anKeyframes . fst) (nodeAnimation node))) of
  end : _ -> kfStyle end `over` nodeStyle node
  []      -> nodeStyle node

-- | Measures a widget in its own place, with its padding, background and
-- taps. The parent sees to its margins.
lay :: Inputs -> Path -> Two Size -> Widget -> Box
lay inputs path spec widget = Box size paint
  where
    node = unwrap widget
    style = finalStyle node
    scale = inScale inputs
    -- A background shows where a box ends, so it needs less padding.
    down = if isJust (wsBackgroundColor style) then spacing else rows
    pad = Two (maybe 0 (columns scale) (wsPadding style)) (maybe 0 (down scale) (wsPaddingY style <|> wsPadding style))
    most = spec { wide = maybe id (limit . columns scale) (wsMaxWidth style) (wide spec) }
    content = core inputs path node (shrink <$> 2 * pad <*> most)
    size = resolve <$> most <*> boxSize content + 2 * pad
    tap = case nodeWidget node of
      Button config | not (bcEnabled config) -> Nothing
      _                                      -> nodeTap node
    tappable = isJust tap || isJust (nodeHold node)
    -- We still need the positions of hidden lists.
    paint ctx rect@(Rect at room)
      | nodeHidden node = mempty { outViews = Bag (map unreachable (run (outViews drawn)) ++) }
      | otherwise = drawn
      where
        drawn = background <> border <> target <> boxPaint content ctx { ctxClip = clip, ctxTap = taps, ctxHold = holds } inner <> highlight
        taps = tap <|> ctxTap ctx
        holds = nodeHold node <|> ctxHold ctx
        clip = overlap (ctxClip ctx) rect
        inner = Rect (at + pad) (max 0 <$> room - 2 * pad)
        background = case wsBackgroundColor style of
          Just colour | colorAlpha colour > 0 -> op (Fill clip colour) <> mempty { outCovers = one clip }
          _                                   -> mempty
        -- We only draw a border inside the padding, because it needs its own cells.
        border = case wsBorderColor style of
          Just colour | all (> 0) pad -> outline clip rect plain { lookColor = Just colour }
          _                           -> mempty
        target = if tappable then reach ctx path rect (Tap taps holds) else mempty
        highlight
          | tappable, fmap fst (ctxFocus ctx) == Just path, not (isEmpty clip) = op (Highlight clip)
          | otherwise = mempty

-- | The user can't scroll this with the mouse or the keys.
unreachable :: Viewport -> Viewport
unreachable view = view { viewVisible = Rect 0 0 }

-- | Let the user tap or type in something. This also covers what is under it.
reach :: Ctx -> Path -> Rect -> Target -> Out
reach ctx path rect target = mempty { outFocus = one (Focusable path clip target scrollers), outCovers = one clip }
  where
    clip = overlap (ctxClip ctx) rect
    scrollers = [ (scroll, along axis (rectAt rect) - start, along axis (rectSize rect)) | (scroll, axis, start) <- ctxScrollers ctx ]

-- | Draw a line along the edges of a box.
outline :: Rect -> Rect -> Look -> Out
outline clip (Rect at (Two w h)) look = mconcat $ edge 0 "\x250c" "\x2510" : edge (h - 1) "\x2514" "\x2518"
  : [ write clip (at + Two x y) "\x2502" look | y <- [1 .. h - 2], x <- [0, w - 1] ]
  where edge y left right = write clip (at + Two 0 y) (left <> Text.replicate (w - 2) "\x2500" <> right) look

-- | Measures what a node is, inside its padding.
core :: Inputs -> Path -> Node -> Two Size -> Box
core inputs path node spec = case nodeWidget node of
  Text config ->
    let look = (fontLook (tcFontConfig config)) { lookColor = tcTextColor config }
    in label (tcLabel config) look
  Button config ->
    let look = (fontLook (bcFontConfig config)) { lookColor = bcTextColor config, lookDim = not (bcEnabled config) }
        caption = case wsBackgroundColor style of
          Just _  -> " " <> bcLabel config <> " "
          Nothing -> "[ " <> bcLabel config <> " ]"
    in label caption look
  TextInput config
    -- Show the label on the line above.
    | not (Text.null (tiLabel config)) -> fst $ linear inputs path Vertical spec
        [ item (text (tiLabel config))
        , item (Styled defaultStyle { wsMaxLines = wsMaxLines style } (TextInput config { tiLabel = "" })) ]
    | otherwise -> input path style spec config
  Switch config -> label (if swOn config then "[\x25cf ]" else "[ \x25cb]") plain
  Badge config ->
    label ("(" <> Text.pack (show (bdCount config)) <> ")") plain { lookBold = True, lookDim = bdQuiet config }
  Image config -> case icSource config of
    ImageResource name -> centred (symbol name) plain
    ImageIcon name color -> centred (symbol name) plain { lookColor = Just color }
    ImageStream _ -> centred "\x25b6" plain
    source -> picture source (icScaleType config)
  WebView config -> label ("[" <> wvUrl config <> "]") plain
  MapView config ->
    label ("[map " <> Text.pack (show (mvLatitude config)) <> ", " <> Text.pack (show (mvLongitude config)) <> "]") plain
  Column settings -> line Vertical settings
  Row settings -> line Horizontal settings
  LazyColumn config -> scroller inputs path Vertical (Just config) spec (lcItems config)
  Stack items -> stacked inputs path spec items
  -- The wrappers are gone already.
  _ -> Box 0 (\_ _ -> mempty)
  where
    style = finalStyle node
    line axis settings
      | lsScrollable settings = scroller inputs path axis Nothing spec (lsWidgets settings)
      | otherwise = fst (linear inputs path axis spec (lsWidgets settings))
    label = textBox spec style
    symbol name = fromMaybe "\x25aa" (inGlyph inputs name)
    centred glyph look =
      let size = Two (max 1 (textWidth glyph)) 1
      in Box (resolve <$> spec <*> size) $ \ctx (Rect at room) ->
        write (ctxClip ctx) (at + ((`div` 2) <$> room - size)) glyph look
    picture source scaleType =
      Box (resolve <$> spec <*> Two 2 1) $ \ctx rect ->
        let clip = overlap (ctxClip ctx) rect
            Scale perColumn perRow = inScale inputs
            radius = fromMaybe 0 (sameRadius =<< wsCorners style)
        in if isEmpty clip then mempty else op (Picture rect clip source scaleType (radius / perColumn, radius * 2 / perRow))

-- | Big text has no other way to stand out.
fontLook :: Maybe FontConfig -> Look
fontLook = \case
  Just font -> plain { lookBold = fontWeight font /= FontRegular || fontSize font >= 20
                     , lookItalic = fontSlant font == FontItalic }
  Nothing   -> plain

-- | Text wrapped to the width it has.
textBox :: Two Size -> WidgetStyle -> Text -> Look -> Box
textBox spec style caption look =
  Box (resolve <$> spec <*> Two (maximum (0 : map textWidth shown)) (length shown)) $ \ctx (Rect at (Two w h)) ->
    mconcat
      [ write (ctxClip ctx) (at + Two (indent w line) row') line look
      | (row', line) <- zip [0 ..] (take h (wrapped w)) ]
  where
    shown = wrapped (fromMaybe maxBound (bound (wide spec)))
    -- The last line shown runs on into what's cut.
    wrapped w = case (wsMaxLines style, breakLines w caption) of
      (Just n, lines') | n > 0, (before, (start, _) : _ : _) <- splitAt (n - 1) lines' ->
        map snd before ++ [fitWidth (w - 1) (Text.replace "\n" " " (Text.drop start caption)) <> "\x2026"]
      (_, lines') -> map snd lines'
    indent w line = case wsTextAlign style of
      Just AlignCenter -> (w - textWidth line) `div` 2
      Just AlignEnd    -> w - textWidth line
      _                -> 0

input :: Path -> WidgetStyle -> Two Size -> TextInputConfig -> Box
input path style spec config = Box (Two width height) $ \ctx rect@(Rect at (Two w h)) ->
  let clip = ctxClip ctx
      focus = lookup path (maybeToList (ctxFocus ctx))
      lines' = broken w
      (cursorLine, cursorColumn) = cursorAt lines' (if empty then 0 else maybe 0 (min (Text.length value)) focus)
      -- A single line follows the cursor once it's too long.
      skipped
        | multiline = Two 0 (max 0 (cursorLine - h + 1))
        | otherwise = Two (max 0 (cursorColumn - w + 1)) 0
      Two x y = at + Two cursorColumn cursorLine - skipped
      -- Without a background, an underline the whole width shows where it is.
      underlined = isNothing (wsBackgroundColor style)
      padded t = if underlined then t <> Text.replicate (w - textWidth t) " " else t
  in reach ctx path rect (Input (tiOnChange config) config)
    <> mconcat
      [ write clip (at + Two 0 row') (padded (if empty then t else dropWidth (wide skipped) t)) look { lookUnderline = underlined }
      | (row', (_, t)) <- zip [0 ..] (take h (drop (high skipped) lines')) ]
    <> mempty { outCursor = if isJust focus && inside x y clip then Just (x, y) else Nothing }
  where
    multiline = tiInputType config == InputMultiline
    value = tiValue config
    empty = Text.null value
    shown
      | empty = tiHint config
      | tiInputType config == InputPassword = Text.replicate (Text.length value) "\x2022"
      | otherwise = value
    look = (fontLook (tiFontConfig config)) { lookColor = tiTextColor config, lookDim = empty }
    broken w = if multiline then breakLines w shown else [(0, Text.replace "\n" " " shown)]
    width = resolve (wide spec) (maximum (1 : map (textWidth . snd) (broken (fromMaybe maxBound (bound (wide spec))))) + 1)
    count = length (broken width)
    height = resolve (high spec) (maybe count (min count) (wsMaxLines style))

-- | A column or row, like Android's LinearLayout. This also returns the start of
-- each child along the axis.
linear :: Inputs -> Path -> Axis -> Two Size -> [LayoutItem] -> (Box, [Int])
linear inputs path axis spec items
  -- We are as long as the children, so there is no space left. The children with
  -- a weight share their own space instead.
  | not exact, any (isJust . childWeight) kids =
      linear inputs path axis (turned axis (Exactly (along axis size)) (across axis spec)) items
  | otherwise = (Box size paint, starts)
  where
    kids = children inputs path (Just axis) items
    exact = case along axis spec of
      Exactly _ -> True
      _         -> False
    weighted c = exact && isJust (childWeight c)
    margins = (2 *) . childMargin
    measure c length' = lay inputs (childPath c) (turned axis length' breadth) (childWidget c)
      where breadth = childSize (across axis spec) (across axis (margins c)) (across axis (childWant c))
    -- First those without a weight, each with what the others left.
    (used, firsts) = mapAccumL first 0 kids
    first total c
      | weighted c = (before, Nothing)
      | otherwise = (before + along axis (boxSize box), Just box)
      where
        before = total + along axis (margins c)
        box = measure c (childSize (along axis spec) before (along axis (childWant c)))
    -- Then those with one share what is left. We round the ends of the shares, so
    -- that all of it is used.
    spare = max 0 (maybe 0 (subtract used) (bound (along axis spec)))
    weights = [ if weighted c then fromMaybe 0 (childWeight c) else 0 | c <- kids ]
    whole = sum weights
    ends = [ if whole > 0 then floor (fromIntegral spare * upto / whole) else 0 | upto <- scanl (+) 0 weights ]
    shares = zipWith (-) (drop 1 ends) ends
    measured = zipWith3 (\c share -> fromMaybe (measure c (Exactly share))) kids shares firsts
    sizes = zipWith (\c box -> boxSize box + margins c) kids measured
    starts = scanl (+) 0 (map (along axis) sizes)
    size = resolve <$> spec <*> turned axis (sum (map (along axis) sizes)) (maximum (0 : map (across axis) sizes))
    final = zipWith (stretch inputs size) kids measured
    paint ctx (Rect at room) = mconcat (zipWith3 put starts kids final)
      where
        put start c box = boxPaint box ctx (Rect (at + turned axis (start + along axis (childMargin c)) beside) (boxSize box))
          where beside = place (childAlign c) (across axis room) (across axis (boxSize box)) (across axis (childMargin c))

-- | A scrolling column, row or list, scrolled as the terminal says. Only lists
-- keep at their end.
scroller :: Inputs -> Path -> Axis -> Maybe LazyConfig -> Two Size -> [LayoutItem] -> Box
scroller inputs path axis list spec items = Box size paint
  where
    (content, starts) = linear inputs path axis (turned axis Unbounded (across axis spec)) items
    keyed = zip (zipWith resolveKeyAtIndex [0 ..] items) starts
    size = resolve <$> spec <*> boxSize content
    full = along axis (boxSize content)
    shown = along axis size
    keep = maybe False lcAtEnd list
    most = max 0 (full - shown)
    -- Chats go by the last item that still exists. The first one can be a
    -- heading, and those move up when older messages are added.
    (home, edge, order) = if keep then (most, shown, IntMap.toDescList) else (0, 0, IntMap.toAscList)
    offset = max 0 . min most $ case inScroll inputs path of
      Just (At cells) -> cells
      Just (Held held)
        | found@(at : _) <- [ start - cell | (cell, key) <- order held, Just start <- [lookup key keyed] ]
        -- If most items are gone, this is another list.
        , 2 * length found >= IntMap.size held -> at - edge
      _ -> home
    visible = [ (start - offset - edge, key) | ((key, start), end) <- zip keyed (drop 1 starts), start < offset + shown, end > offset ]
    -- Short content sits at the end of a column keeping to it.
    pushed = if keep then max 0 (shown - full) else 0
    paint ctx rect@(Rect at room) = mempty { outViews = one view } <> boxPaint content ctx' (Rect start (turned axis full (across axis room)))
      where
        start = at + turned axis (pushed - offset) 0
        clip = overlap (ctxClip ctx) rect
        ctx' = ctx { ctxClip = clip, ctxScrollers = (path, axis, along axis start) : ctxScrollers ctx }
        view = Viewport
          { viewPath = path
          , viewVisible = clip
          , viewShown = shown
          , viewContent = full
          , viewOffset = offset
          , viewHeld = if offset == home then Nothing else Just (Held (IntMap.fromList visible))
          , viewScrolled = (\config -> (lcOnScroll config, lcJump config)) <$> list
          , viewItems = map fst keyed
          }

-- | Children over each other, like Android's FrameLayout. Those covered by
-- a later one can't be reached.
stacked :: Inputs -> Path -> Two Size -> [LayoutItem] -> Box
stacked inputs path spec items = Box size paint
  where
    kids = children inputs path Nothing items
    margins = (2 *) . childMargin
    first = [ lay inputs (childPath c) (childSize <$> spec <*> margins c <*> childWant c) (childWidget c) | c <- kids ]
    size = resolve <$> spec <*> foldl' (liftA2 max) 0 (zipWith (\c box -> boxSize box + margins c) kids first)
    final = zipWith (stretch inputs size) kids first
    paint ctx (Rect at room) = foldl' layer mempty (zip kids final)
      where
        clip = overlap (ctxClip ctx) (Rect at room)
        layer below (c, box) = below { outFocus = Bag (filter (not . covered . focusVisible) (run (outFocus below)) ++)
                                     , outViews = Bag (map hide (run (outViews below)) ++) } <> above
          where
            above = boxPaint box ctx (Rect (at + (place (childAlign c) <$> room <*> boxSize box <*> childMargin c)) (boxSize box))
            hide view = if covered (viewVisible view) then unreachable view else view
            -- The user can scroll to invisible widgets unless this covers the whole stack.
            covered rect
              | isEmpty rect = not (isEmpty clip) && under clip
              | otherwise    = under rect
            under rect = any (within rect) (run (outCovers above))

-- Text.

textWidth :: Text -> Int
textWidth = Text.foldl' (\n c -> n + charWidth c) 0

charWidth :: Char -> Int
charWidth c = max 0 (safeWcwidth c)

-- | Remove characters without a width, except for marks and Korean vowels,
-- because those belong to the character before them. Terminals execute control
-- characters, and some draw the rest of the line in other columns after a
-- joiner or a variation selector.
drawable :: Text -> Text
drawable = Text.filter (\c -> charWidth c > 0 || (isMark c || isAlpha c) && (c < '\xfe00' || c > '\xfe0f'))

-- | The longest start of a text that fits a width.
fitWidth :: Int -> Text -> Text
fitWidth most t = Text.take (go 0 0 (Text.unpack t)) t
  where
    go n _ [] = n
    go n w (c : cs)
      | w + charWidth c > most = n
      | otherwise = go (n + 1) (w + charWidth c) cs

-- | Drop a number of columns from the start of a text. Half of a wide
-- character becomes a space.
dropWidth :: Int -> Text -> Text
dropWidth n t = case Text.uncons rest of
  Just (c, after) | gone < n -> Text.replicate (gone + charWidth c - n) " " <> Text.dropWhile ((== 0) . charWidth) after
  _ -> rest
  where
    fits = fitWidth n t
    gone = textWidth fits
    rest = Text.drop (Text.length fits) t

-- | Lines of a text wrapped at spaces to a width, each with where it
-- starts in the text.
breakLines :: Int -> Text -> [(Int, Text)]
breakLines most whole = concat (snd (mapAccumL paragraph 0 (Text.splitOn "\n" whole)))
  where
    width = max 1 most
    paragraph at para = (at + Text.length para + 1, wrap at para)
    wrap at t
      | Text.null (Text.drop (Text.length fits) t) = [(at, t)]
      | otherwise = (at, Text.stripEnd line) : wrap (at + cut) rest
      where
        fits = fitWidth width t
        -- One more, to see if a space comes right after a word that fits.
        cut = case Text.breakOnEnd " " (fitWidth (width + 1) t) of
          (before, _) | Text.length before > 1 -> Text.length before
          _                                    -> max 1 (Text.length fits)
        (line, rest) = Text.splitAt cut t

-- | The line and column of a position in a text broken into lines.
cursorAt :: [(Int, Text)] -> Int -> (Int, Int)
cursorAt lines' pos = case reverse (zip [0 ..] (takeWhile ((<= pos) . fst) lines')) of
  (n, (start, line)) : _ -> (n, textWidth (Text.take (pos - start) line) + if pos - start > Text.length line then 1 else 0)
  [] -> (0, 0)

-- | One line, cut to what the clip shows.
write :: Rect -> Two Int -> Text -> Look -> Out
write (Rect (Two left top) (Two w h)) (Two x y) t look
  | y < top || y >= top + h || Text.null shown = mempty
  | otherwise = op (Write start y shown look)
  where
    start = max x left
    shown = fitWidth (left + w - start) (dropWidth (start - x) t)
