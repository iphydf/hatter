{-# LANGUAGE ImportQualifiedPost #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE MonadComprehensions #-}
-- | Rendering engine that converts a 'Widget' tree into native UI
-- via the C bridge.
--
-- Uses an incremental diff strategy: on each render, the new widget
-- tree is compared against the previously rendered tree.  We keep a
-- native node if it can show the new widget, and set only the changed
-- properties.  Otherwise, we destroy it and create another one.
--
-- Callbacks are stored in a shared 'ActionState' registry that is
-- never cleared during rendering — handles inside widget configs
-- reference stable entries in the registry.
module Hatter.Render
  ( RenderState(..)
  , RenderedNode(..)
  , newRenderState
  , renderWidget
  , resetRender
  , dispatchEvent
  , dispatchTextEvent
  , bindLazyRow
  , lazyItemKey
  , lazyItemShape
  , dispatchScrollEvent
  )
where

import           Control.Applicative   ((<|>))
import           Control.Exception     (onException)
import           Control.Monad         (forM, forM_, mfilter, unless, when)
import           Data.Bits             (complement, (.&.))
import           Data.Int              (Int32)
import qualified Data.IntMap.Strict    as IntMap
import           Data.IORef            (IORef, modifyIORef', newIORef,
                                        readIORef, writeIORef)
import           Data.List             (elemIndex, mapAccumL)
import           Data.Map.Strict       (Map)
import qualified Data.Map.Strict       as Map
import           Data.Maybe            (fromMaybe, isJust, isNothing)
import           Data.Sequence         (Seq)
import qualified Data.Sequence         as Seq
import           Data.Text             (Text, pack)
import           Hatter.Action         (Action (..), ActionState, OnChange (..),
                                        OnScroll (..), lookupAction,
                                        lookupScrollAction, lookupTextAction)
import           Hatter.Animation      (AnimationState (..), animate,
                                        cancelTween)
import           Hatter.Lifecycle      (platformLog)
import           Hatter.Node           (Node (..), alone, unwrap)
import           Hatter.Style          (NodeStyle, newNodeStyle,
                                        setWidgetStyle, unset)
import           Hatter.Widget         (AnimatedConfig (..), BadgeConfig (..),
                                        ButtonConfig (..), Color (..),
                                        FontConfig (..), FontFamily (..),
                                        FontSlant (..), FontWeight (..),
                                        ImageConfig (..), ImageSource (..),
                                        Jump (..), Keyframe (..),
                                        LayoutItem (..), LayoutSettings (..),
                                        LazyConfig (..),
                                        MapViewConfig (..), ResourceName (..),
                                        SwitchConfig (..), TextConfig (..),
                                        TextInputConfig (..),
                                        WebViewConfig (..), Widget (..),
                                        WidgetKey (..), WidgetStyle (..),
                                        colorToHex, column,
                                        resolveKeyAtIndex)

import qualified Hatter.UIBridge       as Bridge

-- ---------------------------------------------------------------------------
-- Rendered tree: retained structure for incremental diffing
-- ---------------------------------------------------------------------------

-- | A native node. We store all settings, without the children, to find the ones
-- that change.
data RenderedNode = RenderedNode
  { renderedNodeId   :: !Int32
  , renderedShows    :: !Node
  , renderedStyle    :: !NodeStyle
  , renderedChildren :: ![(Maybe WidgetKey, RenderedNode)]
    -- ^ Children of a 'Column', 'Row' or 'Stack' by key.
  }

-- | A 'LazyColumn''s items, and the rows the platform made for it so far,
-- each a native column node with the position and item it shows last.
data LazyRows = LazyRows
  { lrItems :: Seq LayoutItem
  , lrRows  :: Map Int32 (Int, RenderedNode)
  }

-- ---------------------------------------------------------------------------
-- Render state
-- ---------------------------------------------------------------------------

-- | Mutable state for the rendering engine.
-- Holds a reference to the shared 'ActionState' callback registry
-- and the previously rendered tree for incremental diffing.
data RenderState = RenderState
  { rsActionState    :: ActionState
    -- ^ Shared callback registry (never cleared during rendering).
  , rsRenderedTree   :: IORef (Maybe RenderedNode)
    -- ^ The previously rendered tree, or 'Nothing' for the first render.
  , rsHalfChanged    :: IORef Bool
    -- ^ Whether an exception left the native views half changed.
  , rsLists          :: IORef (Map Int32 LazyRows)
    -- ^ All rendered 'LazyColumn's by native node ID.
  , rsAnimationState :: AnimationState
    -- ^ Mutable animation tween registry.
  }

-- | Create a fresh 'RenderState' wrapping the given 'ActionState'
-- and 'AnimationState'.
newRenderState :: ActionState -> AnimationState -> IO RenderState
newRenderState actionState animState = do
  renderedTree <- newIORef Nothing
  halfChanged <- newIORef False
  lists <- newIORef Map.empty
  pure RenderState
    { rsActionState    = actionState
    , rsRenderedTree   = renderedTree
    , rsHalfChanged    = halfChanged
    , rsLists          = lists
    , rsAnimationState = animState
    }

-- ---------------------------------------------------------------------------
-- Bridge helpers
-- ---------------------------------------------------------------------------

-- | Set a font on a rendered node, or the one it was made with again.
applyFontConfig :: Int32 -> Maybe FontConfig -> IO ()
applyFontConfig nodeId (Just font) = do
  Bridge.setNumProp nodeId Bridge.PropFontSize (fontSize font)
  Bridge.setNumProp nodeId Bridge.PropFontStyle . Bridge.styleCode $
    [Bridge.StyleBold | fontWeight font == FontBold] <> [Bridge.StyleMedium | fontWeight font == FontMedium]
      <> [Bridge.StyleMonospace | fontFamily font == FontMonospace] <> [Bridge.StyleItalic | fontSlant font == FontItalic]
applyFontConfig nodeId Nothing = Bridge.setNumProp nodeId Bridge.PropFontSize unset

-- | Set a text color on a rendered node (the per-config color, see
-- 'tcTextColor'), or the one it was made with again.
applyTextColor :: Int32 -> Maybe Color -> IO ()
applyTextColor nodeId = Bridge.setStrProp nodeId Bridge.PropColor . maybe "" colorToHex

-- | Set a field on a node where it differs from the old widget's, or
-- where there is no old one, on a new node.
changed :: Eq a => Maybe c -> c -> (c -> a) -> (a -> IO ()) -> IO ()
changed old new field set = when ((field <$> old) /= Just (field new)) (set (field new))

-- | As 'changed', for a field the platform has its own value for, which a
-- new node has already.
override :: Eq a => Maybe c -> c -> (c -> Maybe a) -> (Maybe a -> IO ()) -> IO ()
override old new field set = when ((field =<< old) /= field new) (set (field new))

-- | A text's fields on its node, all or those that changed from the old
-- one's (see 'changed').
setText :: Int32 -> Maybe TextConfig -> TextConfig -> IO ()
setText nodeId old new = do
  changed old new tcLabel (Bridge.setStrProp nodeId Bridge.PropText)
  override old new tcFontConfig (applyFontConfig nodeId)
  override old new tcTextColor (applyTextColor nodeId)

setButton :: Int32 -> Maybe ButtonConfig -> ButtonConfig -> IO ()
setButton nodeId old new = do
  changed old new bcLabel (Bridge.setStrProp nodeId Bridge.PropText)
  override old new bcFontConfig (applyFontConfig nodeId)
  override old new bcTextColor (applyTextColor nodeId)
  changed old new bcEmphasis (Bridge.setNumProp nodeId Bridge.PropEmphasis . Bridge.code)
  changed old new bcEnabled (Bridge.setNumProp nodeId Bridge.PropEnabled . Bridge.code)

setBadge :: Int32 -> Maybe BadgeConfig -> BadgeConfig -> IO ()
setBadge nodeId old new = do
  changed old new bdCount (Bridge.setNumProp nodeId Bridge.PropCount . fromIntegral)
  changed old new bdQuiet (Bridge.setNumProp nodeId Bridge.PropQuiet . Bridge.code)

-- | A text input's fields: as 'setText', keeping the node and so the
-- cursor, focus and keyboard. We focus it when 'tiAutoFocus' turns on.
setTextInput :: Int32 -> Maybe TextInputConfig -> TextInputConfig -> IO ()
setTextInput nodeId old new = do
  -- Qt only moves the label into the border if it's set before the text.
  changed old new tiLabel (Bridge.setStrProp nodeId Bridge.PropFieldLabel)
  changed old new tiValue (Bridge.setStrProp nodeId Bridge.PropText)
  changed old new tiHint (Bridge.setStrProp nodeId Bridge.PropHint)
  changed old new tiInputType (Bridge.setNumProp nodeId Bridge.PropInputType . Bridge.code)
  override old new tiFontConfig (applyFontConfig nodeId)
  override old new tiTextColor (applyTextColor nodeId)
  when (tiAutoFocus new && not (any tiAutoFocus old)) $
    Bridge.setNumProp nodeId Bridge.PropAutoFocus 1

-- | Set the properties of a widget on a node. If there is an old widget, we only
-- set the properties that changed.
setWidget :: Int32 -> Maybe Widget -> Widget -> IO ()
setWidget nodeId old = \case
  Text new         -> setText nodeId [was | Text was <- old] new
  Button new       -> setButton nodeId [was | Button was <- old] new
  Switch new       -> changed [was | Switch was <- old] new swOn (number Bridge.PropChecked . Bridge.code)
  Badge new        -> setBadge nodeId [was | Badge was <- old] new
  TextInput new    -> setTextInput nodeId [was | TextInput was <- old] new
  LazyColumn new   -> setList nodeId [was | LazyColumn was <- old] new
  Image config | isNothing old -> do
    case icSource config of
      ImageResource (ResourceName name) -> string Bridge.PropImageResource name
      ImageIcon (ResourceName name) color -> string Bridge.PropImageResource name >> applyTextColor nodeId (Just color)
      ImageData bytes                   -> Bridge.setImageData nodeId bytes
      ImageFile path                    -> string Bridge.PropImageFile (pack path)
      ImageStream key                   -> string Bridge.PropImageStream key
    number Bridge.PropScaleType (Bridge.code (icScaleType config))
  WebView config | isNothing old -> string Bridge.PropWebViewUrl (wvUrl config)
  MapView config | isNothing old -> do
    number Bridge.PropMapLat (mvLatitude config)
    number Bridge.PropMapLon (mvLongitude config)
    number Bridge.PropMapZoom (mvZoom config)
    number Bridge.PropMapShowUserLoc (Bridge.code (mvShowUserLocation config))
  _                -> pure ()
  where
    string = Bridge.setStrProp nodeId
    number = Bridge.setNumProp nodeId

-- | Get all events that a node handles and the callback IDs.
handlers :: Node -> [(Bridge.EventType, Int32)]
handlers node =
  on Bridge.EventClick actionId (nodeTap node)
    <> on Bridge.EventLongPress actionId (nodeHold node)
    <> on Bridge.EventSwipe actionId (nodeSwipe node)
    <> case nodeWidget node of
      TextInput config  -> on Bridge.EventTextChange onChangeId (Just (tiOnChange config))
      MapView config    -> on Bridge.EventTextChange onChangeId (mvOnRegionChange config)
      LazyColumn config -> on Bridge.EventScrolled onScrollId (lcOnScroll config)
      WebView config | isNothing (nodeTap node) -> on Bridge.EventClick actionId (wvOnPageLoad config)
      _                 -> []
  where on event callbackId = foldMap (\callback -> [(event, callbackId callback)])

-- ---------------------------------------------------------------------------
-- Reusing native nodes
-- ---------------------------------------------------------------------------

-- | Get the native node type for a widget.
nodeType :: Widget -> Bridge.NodeType
nodeType = \case
  Text _            -> Bridge.NodeText
  Button _          -> Bridge.NodeButton
  TextInput _       -> Bridge.NodeTextInput
  Switch _          -> Bridge.NodeSwitch
  Badge _           -> Bridge.NodeBadge
  Image _           -> Bridge.NodeImage
  WebView _         -> Bridge.NodeWebView
  MapView _         -> Bridge.NodeMapView
  Column settings   -> if lsScrollable settings then Bridge.NodeScrollView else Bridge.NodeColumn
  Row settings      -> if lsScrollable settings then Bridge.NodeHorizontalScrollView else Bridge.NodeRow
  Stack _           -> Bridge.NodeStack
  LazyColumn _      -> Bridge.NodeLazyColumn
  Styled _ w        -> nodeType w
  Labelled _ w      -> nodeType w
  Covered _ w       -> nodeType w
  Hidden _ w        -> nodeType w
  Animated _ w      -> nodeType w
  Tappable _ w      -> nodeType w
  LongPressable _ w -> nodeType w
  Swipeable _ w     -> nodeType w

-- | Get the children of a 'Column', 'Row' or 'Stack'.
childrenOf :: Widget -> [LayoutItem]
childrenOf = \case
  Column settings -> lsWidgets settings
  Row settings    -> lsWidgets settings
  Stack items     -> items
  _               -> []

-- | Get the settings of a node that we can't remove again, as one bit for each.
lasting :: Node -> Int
lasting node = foldl' (\bits has -> 2 * bits + fromEnum has) 0
  [ isJust (nodeTap node)
  , isJust (nodeHold node)
  , isJust (nodeSwipe node)
  , isJust (nodeLabel node)
  , any (isJust . lcOnScroll) list
  , any lcAtEnd list
  , styled (isJust . wsTouchPassthrough)
  , control && styled (isJust . wsPadding)
  , control && styled (\style -> isJust (wsPadding style <|> wsPaddingY style))
  , control && styled (isJust . wsTextAlign)
  ]
  where
    list = [config | LazyColumn config <- Just (nodeWidget node)]
    styled check = check (nodeStyle node) || any (any (check . kfStyle) . anKeyframes . fst) (nodeAnimation node)
    -- The platforms set a padding and an alignment on new ones of these.
    control = case nodeWidget node of
      Button _    -> True
      TextInput _ -> True
      Switch _    -> True
      Badge _     -> True
      _           -> False

-- | Check if the native node of one widget can show another one. We don't change a
-- node for a hidden widget, so any node can do that.
canShow :: Node -> Node -> Bool
canShow old new = nodeHidden new
  || nodeType (nodeWidget old) == nodeType (nodeWidget new)
  && (kept == 0 || kept .&. complement (lasting new) == 0)
  && case nodeWidget old of
    -- We only set the properties of these on new nodes.
    Image _   -> unchanged
    WebView _ -> unchanged
    MapView _ -> unchanged
    _         -> True
  where
    -- Most nodes have none of these.
    kept = lasting old
    unchanged = nodeWidget old == nodeWidget new

-- ---------------------------------------------------------------------------
-- Incremental diff algorithm
-- ---------------------------------------------------------------------------

-- | Render a widget into a new node or into an existing one. An existing node must
-- be able to show the widget (see 'canShow'). We only hide the node of a hidden
-- widget. If the widget was never shown, we hide an empty node instead.
renderNode :: RenderState -> Maybe RenderedNode -> Node -> IO RenderedNode
renderNode rs rendered new | nodeHidden new = do
  node <- maybe (renderNode rs Nothing (unwrap (Stack []))) pure rendered
  unless (nodeHidden (renderedShows node)) $ Bridge.setNumProp (renderedNodeId node) Bridge.PropHidden 1
  pure node { renderedShows = (renderedShows node) { nodeHidden = True } }
renderNode rs rendered new = do
  nodeId <- maybe (Bridge.createNode (nodeType (nodeWidget new))) (pure . renderedNodeId) rendered
  style <- maybe (newNodeStyle nodeId) (pure . renderedStyle) rendered
  forM_ [config | LazyColumn config <- Just (nodeWidget new)] $ setItems rs nodeId . lcItems
  unless same $ setWidget nodeId (nodeWidget <$> old) (nodeWidget new)
  children <- renderChildren rs nodeId (foldMap renderedChildren rendered) (childrenOf (nodeWidget new))
  unless same $ setWidgetStyle style (nodeStyle new)
  -- Unchanged nodes need this too, because the animation can end between two renders.
  animate (rsAnimationState rs) style (nodeAnimation =<< old) (nodeAnimation new)
  unless same $ do
    override old new nodeLabel (mapM_ (Bridge.setStrProp nodeId Bridge.PropLabel))
    when (any nodeCovered old /= nodeCovered new) $ Bridge.setNumProp nodeId Bridge.PropCovered (Bridge.code (nodeCovered new))
    when (any nodeHidden old) $ Bridge.setNumProp nodeId Bridge.PropHidden 0
    forM_ (handlers new) $ \handler ->
      unless (handler `elem` foldMap handlers old) $ uncurry (Bridge.setHandler nodeId) handler
  pure (RenderedNode nodeId (fromMaybe itself unchanged) style children)
  where
    old = renderedShows <$> rendered
    itself = alone new
    -- Most nodes don't change, so we compare all settings at once. We keep the old
    -- ones then, because the garbage collector doesn't have to copy them again.
    unchanged = mfilter (== itself) old
    same = isJust unchanged

-- | Diff container children.  A native view loses state like the focus when
-- we remove it from its parent.  So we only remove the children that are gone
-- or moved behind others, and insert new ones between those that stay.
renderChildren :: RenderState -> Int32 -> [(Maybe WidgetKey, RenderedNode)] -> [LayoutItem] -> IO [(Maybe WidgetKey, RenderedNode)]
renderChildren rs parent = inPlace 0
  where
    -- Most children stay in their places. We only search for the others.
    inPlace index ((oldKey, child) : old) (LayoutItem key widget : new)
      | node <- unwrap widget, key == oldKey, renderedShows child `canShow` node = do
          rendered <- renderNode rs (Just child) node
          ((key, rendered) :) <$> inPlace (index + 1) old new
    inPlace _ [] [] = pure []
    inPlace start old new = do
      let nodes = [(key, unwrap widget) | LayoutItem key widget <- new]
          (gone, matched) = matchChildren old nodes
          inOrder latest child = maybe (latest, False) (\(index, _) -> (max latest index, index > latest)) child
          stay = snd (mapAccumL inOrder (-1) matched)
          remove child = Bridge.removeChild parent (renderedNodeId child)
      forM_ gone $ \child -> remove child >> destroyNode rs child
      sequence_ [remove child | (Just (_, child), False) <- zip matched stay]
      forM (zip3 [start ..] nodes (zip matched stay)) $ \(index, (key, node), (child, stays)) -> do
        rendered <- renderNode rs (snd <$> child) node
        unless stays $ Bridge.addChild parent (renderedNodeId rendered) index
        pure (key, rendered)

-- | Find an old child for each new one, and return the unused ones and the
-- index of each match.  Children with a key only match that key.  The others
-- match by index, counted from the end or else from the start, so that widgets
-- can come and go between them.
matchChildren :: [(Maybe WidgetKey, RenderedNode)] -> [(Maybe WidgetKey, Node)] -> ([RenderedNode], [Maybe (Int, RenderedNode)])
matchChildren old new = (map snd (IntMap.elems left), matched)
  where
    (left, matched) = mapAccumL match (IntMap.fromList (zip [0 ..] old)) (zip [0 ..] new)
    -- Several children can have the same key. We use each child once.
    match unused (index, (key, node)) = case
      [ (found, child)
      | found <- maybe [index + shorter, index] (\(WidgetKey k) -> IntMap.findWithDefault [] k byKey) key
      , Just (oldKey, child) <- [IntMap.lookup found unused], oldKey == key, renderedShows child `canShow` node ] of
        first : _ -> (IntMap.delete (fst first) unused, Just first)
        []        -> (unused, Nothing)
    shorter = length old - length new
    byKey = IntMap.fromListWith (flip (<>)) [(k, [index]) | (index, (Just (WidgetKey k), _)) <- zip [0 ..] old]

-- | Destroy a native node and all nodes in it.
destroyNode :: RenderState -> RenderedNode -> IO ()
destroyNode rs node = do
  rows <- lrRows <$> lazyRows rs nodeId
  mapM_ (destroyNode rs) (map snd (renderedChildren node) <> map snd (Map.elems rows))
  modifyIORef' (rsLists rs) (Map.delete nodeId)
  cancelTween (rsAnimationState rs) nodeId
  Bridge.destroyNode nodeId
  where nodeId = renderedNodeId node

-- ---------------------------------------------------------------------------
-- Lazy columns
-- ---------------------------------------------------------------------------

-- | Set the properties of a lazy column. A new one doesn't jump.
setList :: Int32 -> Maybe LazyConfig -> LazyConfig -> IO ()
setList listId old new = do
  changed old new lcAtEnd (Bridge.setNumProp listId Bridge.PropKeepAtEnd . Bridge.code)
  when (any ((/= lcJump new) . lcJump) old) $ case jumpTo (lcJump new) of
    Nothing  -> Bridge.setNumProp listId Bridge.PropScrollToEnd (fromIntegral (jumpCount (lcJump new)))
    Just key -> forM_ (elemIndex key (zipWith resolveKeyAtIndex [0 ..] (lcItems new))) $
      Bridge.setNumProp listId Bridge.PropScrollToItem . fromIntegral

-- | Set the items of a lazy column.  With the same keys in
-- the same places, render the new items into the rows made so far; else
-- have the platform show the items again, which renders each row's new
-- item into it.
setItems :: RenderState -> Int32 -> [LayoutItem] -> IO ()
setItems rs listId new = do
  old <- Map.lookup listId <$> readIORef (rsLists rs)
  let items = Seq.fromList new
      keys = Seq.mapWithIndex resolveKeyAtIndex
      rows = foldMap lrRows old
  modifyIORef' (rsLists rs) (Map.insert listId (LazyRows items rows))
  if fmap (keys . lrItems) old == Just (keys items)
    then forM_ (Map.toList rows) $ \(rowId, (position, _)) -> bindLazyRow rs listId rowId position
    else Bridge.setNumProp listId Bridge.PropItemCount (fromIntegral (length items))

-- | Render a 'LazyColumn''s item into one of its rows, as the platform
-- asks while it scrolls: into the row with the given node ID, or a new
-- one for 0.  Gives the row's node ID, or 0 if there is no such list or
-- item, as after the platform dropped the views.
bindLazyRow :: RenderState -> Int32 -> Int32 -> Int -> IO Int32
bindLazyRow rs listId rowId position = changingViews rs $ do
  LazyRows items rows <- lazyRows rs listId
  case Seq.lookup position items of
    Nothing   -> pure 0
    Just item -> do
      row <- renderNode rs (snd <$> Map.lookup rowId rows) (unwrap (column [liWidget item]))
      let shown list = list { lrRows = Map.insert (renderedNodeId row) (position, row) (lrRows list) }
      renderedNodeId row <$ modifyIORef' (rsLists rs) (Map.adjust shown listId)

-- | The key of a 'LazyColumn''s item, for the platform to keep it on
-- screen when items before it change: its own, else its position.
lazyItemKey :: RenderState -> Int32 -> Int -> IO Int
lazyItemKey rs listId position =
  maybe position (resolveKeyAtIndex position) . Seq.lookup position . lrItems <$> lazyRows rs listId

-- | Get a number for the views of a 'LazyColumn' item. Items with the same
-- number have the same views, so a row can show any of them by only changing
-- their texts. Different views can get the same number. Then the row is
-- diffed as usual.
lazyItemShape :: RenderState -> Int32 -> Int -> IO Int
lazyItemShape rs listId position =
  maybe 0 (shapeOf . liWidget) . Seq.lookup position . lrItems <$> lazyRows rs listId

-- | Get the items and rows of a list. There are none if it is gone.
lazyRows :: RenderState -> Int32 -> IO LazyRows
lazyRows rs listId = Map.findWithDefault (LazyRows Seq.empty Map.empty) listId <$> readIORef (rsLists rs)

-- | Compute a number from the views in a widget and the keys of their
-- children. Texts and styles don't count.
shapeOf :: Widget -> Int
shapeOf widget = foldl mix (fromEnum (nodeType (nodeWidget node))) $ lasting node
  : concat [[resolveKeyAtIndex i item, shapeOf (liWidget item)] | (i, item) <- zip [0 ..] (childrenOf (nodeWidget node))]
  where
    node = unwrap widget
    mix :: Int -> Int -> Int
    mix h x = h * 1000003 + x

-- ---------------------------------------------------------------------------
-- Top-level render entry point
-- ---------------------------------------------------------------------------

-- | Forget the rendered tree and its tweens, after the platform dropped
-- their native views.  The next render creates them all again.
resetRender :: RenderState -> IO ()
resetRender rs = do
  writeIORef (rsRenderedTree rs) Nothing
  writeIORef (rsHalfChanged rs) False
  writeIORef (rsLists rs) Map.empty
  writeIORef (ansTweens (rsAnimationState rs)) IntMap.empty
  writeIORef (ansLoopActive (rsAnimationState rs)) False

-- | Run an action that changes the native views. If a widget throws an exception,
-- the next render creates all views again. Until then, we have no lists, because
-- some of their rows may be gone.
changingViews :: RenderState -> IO a -> IO a
changingViews rs = (`onException` (writeIORef (rsHalfChanged rs) True >> writeIORef (rsLists rs) Map.empty))

-- | Incremental render: diffs the new widget tree against the previously
-- rendered tree and emits only the necessary bridge operations.
--
-- On the first call (no previous tree), performs a full creation.
-- On subsequent calls, reuses unchanged native nodes.
renderWidget :: RenderState -> Widget -> IO ()
renderWidget rs widget = changingViews rs $ do
  halfChanged <- readIORef (rsHalfChanged rs)
  when halfChanged $ Bridge.clear >> resetRender rs
  oldTree <- readIORef (rsRenderedTree rs)
  let node = unwrap widget
      kept = [tree | tree <- oldTree, renderedShows tree `canShow` node]
  when (isNothing kept) $ mapM_ (destroyNode rs) oldTree
  newTree <- renderNode rs kept node
  when (isNothing kept) $ Bridge.setRoot (renderedNodeId newTree)
  writeIORef (rsRenderedTree rs) (Just newTree)

-- ---------------------------------------------------------------------------
-- Event dispatch
-- ---------------------------------------------------------------------------

-- | Dispatch a native click event to the registered Haskell callback.
dispatchEvent :: RenderState -> Int32 -> IO ()
dispatchEvent rs callbackId =
  call "dispatchEvent" callbackId id =<< lookupAction (rsActionState rs) callbackId

-- | Dispatch a native text-change event to the registered Haskell callback.
-- The caller ('Hatter.Entry.haskellOnUITextChange') triggers a re-render
-- after dispatch; the diff algorithm updates TextInput nodes in-place
-- so the native widget is preserved (no cursor reset or flicker).
dispatchTextEvent :: RenderState -> Int32 -> Text -> IO ()
dispatchTextEvent rs callbackId newText =
  call "dispatchTextEvent" callbackId ($ newText) =<< lookupTextAction (rsActionState rs) callbackId

-- | Dispatch where a list is, by the platform's number for it.
dispatchScrollEvent :: RenderState -> Int32 -> Int -> IO ()
dispatchScrollEvent rs callbackId position = case [p | p <- [minBound .. maxBound], fromEnum p == position] of
  p : _ -> call "dispatchScrollEvent" callbackId ($ p) =<< lookupScrollAction (rsActionState rs) callbackId
  []    -> platformLog ("dispatchScrollEvent: unknown position " <> pack (show position))

-- | Call a registered callback. If there is none, we log the ID.
call :: Text -> Int32 -> (callback -> IO ()) -> Maybe callback -> IO ()
call who callbackId = maybe (platformLog (who <> ": unknown callback ID " <> pack (show callbackId)))
