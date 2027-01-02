{-# LANGUAGE OverloadedStrings #-}
-- | Examples of the layout rules. The tests of Android, Qt, browsers and
-- terminals check the place of all boxes. iOS uses the same layout code as Qt.
module Hatter.LayoutCases (layoutCases) where

import Hatter.Widget

-- | Get the rules and their examples. An example fills a widget with the label
-- @screen@, which is 300 wide and 200 high. The label of a box is its place
-- on the screen: x, y, width and height.
layoutCases :: [(String, Widget)]
layoutCases = map (fmap screen)
  [ ( "children fill the width of a column, unless they are aligned or have a width"
    , column
      [ at "0 0 300 20" box
      , at "0 20 60 20" (aligned SelfStart box)
      , at "120 40 60 20" (aligned SelfCenter box)
      , at "240 60 60 20" (aligned SelfEnd box)
      , at "0 80 100 20" (styled (\s -> s { wsWidth = Just 100 }) box) ] )
  , ( "children are at the top of a row, unless they are aligned"
    , row
      [ at "0 0 60 20" box
      , at "60 90 60 20" (aligned SelfCenter box)
      , at "120 180 60 20" (aligned SelfEnd box)
      , at "180 0 60 200" (aligned SelfStretch box)
      , at "240 0 30 20" (letter 12)
      , at "270 0 30 20" (letter 30) ] )
  , ( "children fill a stack, unless they are aligned"
    , stack
      [ at "0 0 300 200" box
      , at "0 0 60 20" (aligned SelfStart box)
      , at "120 90 60 20" (aligned SelfCenter box)
      , at "240 180 60 20" (aligned SelfEnd box) ] )
  , ( "a margin is around a child, and a padding is around all children"
    , styled (\s -> s { wsPadding = Just 10, wsPaddingY = Just 5 }) $ stack
      [ at "10 5 280 190" box
      , at "20 15 260 170" (margin 10 box)
      , at "220 165 60 20" (margin 10 (aligned SelfEnd box))
      , column
        [ at "10 5 280 20" box
        , at "20 35 260 20" (margin 10 box)
        , at "220 75 60 20" (margin 10 (aligned SelfEnd box)) ] ] )
  , ( "children with a weight share what the others leave, whatever their own size is"
    , column
      [ row
        [ at "10 10 180 20" (margin 10 (weight 3 box))
        , at "200 0 40 20" (size 40 20)
        , at "240 0 60 20" (weight 1 (size 100 20)) ]
      , at "0 40 300 40" (weight 1 box)
      , at "0 80 300 120" (weight 3 box) ] )
  , ( "children with a weight share the length of a row that is only as long as its children"
    , row
      [ row [at "0 0 80 20" (weight 1 box), at "80 0 80 20" (weight 1 (size 100 20))]
      , at "160 0 50 20" (size 50 20) ] )
  , ( "a column in a row is as wide as its widest child, and a row is as high as its highest"
    , row
      [ column
        [ at "0 0 100 20" (size 100 20)
        , at "40 20 60 20" (aligned SelfEnd box)
        , at "0 40 100 20" box ]
      , row
        [ at "100 0 60 50" (aligned SelfStretch (size 60 50))
        , at "160 30 60 20" (aligned SelfEnd box)
        , at "220 0 60 50" (aligned SelfStretch box) ] ] )
  , ( "a child stops at its maximum width"
    , column
      [ at "0 0 120 20" (most 120 box)
      , at "90 20 120 20" (most 120 (aligned SelfCenter (size 200 20)))
      , at "0 40 120 20" (most 120 (styled (\s -> s { wsHeight = Just 20 }) (text ""))) ] )
  , ( "a line break has no width"
    , column [row [text "\n", at "0 0 60 20" box, aligned SelfStretch (size 10 50)]] )
  ]
  where
    screen = Labelled "screen" . styled (\s -> s { wsWidth = Just 300, wsHeight = Just 200 })
    at place = Labelled place . styled (\s -> s { wsBackgroundColor = Just (Color 0 0 0 255) })
    box = size 60 20
    -- The parent can still give this another size.
    size w h = column [fixed w h (text "")]
    fixed w h = styled (\s -> s { wsWidth = Just w, wsHeight = Just h })
    letter font = fixed 30 20 (Text (TextConfig "a" (Just (fontOfSize font)) Nothing))
    aligned to = styled (\s -> s { wsAlignSelf = Just to })
    margin around = styled (\s -> s { wsMargin = Just around })
    weight share = styled (\s -> s { wsWeight = Just share })
    most width = styled (\s -> s { wsMaxWidth = Just width })
    styled change = Styled (change defaultStyle)
