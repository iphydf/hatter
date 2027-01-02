{-# LANGUAGE LambdaCase #-}
-- | Native nodes for widgets. Widgets like 'Styled' don't have a node. They
-- change the node of another widget.
module Hatter.Node
  ( Node(..)
  , alone
  , unwrap
  , over
  )
where

import Control.Applicative ((<|>))
import Data.Text (Text)
import Hatter.Action (Action)
import Hatter.Widget
  ( AnimatedConfig(..)
  , ButtonConfig(..)
  , LayoutItem(..)
  , LayoutSettings(..)
  , LazyConfig(..)
  , SwitchConfig(..)
  , Widget(..)
  , WidgetStyle
  , defaultStyle
  , zipStyles
  )

-- | All settings of a native node. We collect them from a widget that has a node
-- and the widgets around that one.
data Node = Node
  { nodeStyle     :: !WidgetStyle
  , nodeAnimation :: !(Maybe (AnimatedConfig, Widget))
    -- ^ The animation and the animated widget. We start over when the widget
    -- changes.
  , nodeLabel     :: !(Maybe Text)
  , nodeCovered   :: !Bool
  , nodeHidden    :: !Bool
  , nodeTap       :: !(Maybe Action)
  , nodeHold      :: !(Maybe Action)
  , nodeSwipe     :: !(Maybe Action)
  , nodeWidget    :: !Widget
  } deriving Eq

-- | Get the node of a widget. If several widgets set the same thing, the
-- outermost one wins. Of several animations, the innermost one wins.
unwrap :: Widget -> Node
unwrap = \case
  Styled style w         -> let node = unwrap w in node { nodeStyle = style `over` nodeStyle node }
  Labelled label w       -> (unwrap w) { nodeLabel = Just label }
  Covered covered w      -> (unwrap w) { nodeCovered = covered }
  Hidden hidden w        -> (unwrap w) { nodeHidden = hidden }
  Tappable action w      -> (unwrap w) { nodeTap = Just action }
  LongPressable action w -> (unwrap w) { nodeHold = Just action }
  Swipeable action w     -> (unwrap w) { nodeSwipe = Just action }
  Animated config w      -> case w of
    Column settings -> unwrap (Column settings { lsWidgets = each (lsWidgets settings) })
    Row settings    -> unwrap (Row settings { lsWidgets = each (lsWidgets settings) })
    Stack items     -> unwrap (Stack (each items))
    Animated _ _    -> unwrap w
    _               -> let node = unwrap w in node { nodeAnimation = nodeAnimation node <|> Just (config, w) }
    where each = map (\item -> item { liWidget = Animated config (liWidget item) })
  w                      -> Node
    { nodeStyle     = defaultStyle
    , nodeAnimation = Nothing
    , nodeLabel     = Nothing
    , nodeCovered   = False
    , nodeHidden    = False
    , nodeTap       = case w of
        Button config -> Just (bcAction config)
        Switch config -> Just (swAction config)
        _             -> Nothing
    , nodeHold      = Nothing
    , nodeSwipe     = Nothing
    , nodeWidget    = w
    }

-- | Get a node without its children.
alone :: Node -> Node
alone node = case nodeWidget node of
  Column settings   -> node { nodeWidget = Column settings { lsWidgets = [] } }
  Row settings      -> node { nodeWidget = Row settings { lsWidgets = [] } }
  Stack _           -> node { nodeWidget = Stack [] }
  LazyColumn config -> node { nodeWidget = LazyColumn config { lcItems = [] } }
  _                 -> node

-- | Lay the fields of one style over those of another.
over :: WidgetStyle -> WidgetStyle -> WidgetStyle
over = zipStyles (<|>)
