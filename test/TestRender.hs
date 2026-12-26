-- | Check that a render doesn't depend on the renders before it.
module Main (main) where

import Control.Monad (forM, join, replicateM, when)
import Control.Monad.Trans.State.Strict (State, evalState, state)
import Data.IORef (newIORef, readIORef, writeIORef)
import Data.ByteString.Char8 qualified as BS
import Data.Int (Int32)
import Data.List (intercalate)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe, listToMaybe)
import Data.Text (Text)
import Data.Tree (Tree(..))
import Test.Tasty (DependencyType(..), TestTree, adjustOption, defaultMain, sequentialTestGroup)
import Test.Tasty.HUnit (assertFailure, testCase)
import Test.Tasty.QuickCheck
import Unwitch.Convert.Int32 qualified as Int32

import Hatter.Action (Action(..), OnChange(..), OnScroll(..))
import Hatter.AppContext (AppContext(..), derefAppContext)
import Hatter.Entry (haskellOnUIEvent)
import Hatter.LayoutCases (layoutCases)
import Hatter.UIBridge (NodeType, NumProp, StrProp, code)
import Hatter.Widget
import Test.Helpers (makeSimpleApp, withAppContext)
import Test.Views (Platform, Views(..), display, newPlatform, reset, seen)

main :: IO ()
main = do
  platform <- newPlatform
  -- These share the platform, so they can't run at the same time.
  defaultMain $ sequentialTestGroup "render" AllFinish
    [ adjustOption (\(QuickCheckTests n) -> QuickCheckTests (10 * n)) $
        testProperty "a render over others leaves the views a first render makes" $
          forAllShrink similar shrink $ \screens -> not (null screens) ==> sameAsFresh platform screens
    , layoutFile platform
    ]

-- | The tests of Qt and browsers can't run Haskell, so they get the views of the
-- layout cases from this file.
layoutFile :: Platform -> TestTree
layoutFile platform = testCase "desktop/host/layout.json has the layout cases" $ do
  cases <- forM layoutCases $ \(rule, screen) -> do
    (views, _) <- shownAfter platform False [(screen, 0)]
    pure (list [show rule, json (seen views)])
  let new = BS.pack ("[" <> intercalate ",\n" cases <> "]\n")
  -- Git on Windows adds carriage returns.
  old <- BS.filter (/= '\r') <$> BS.readFile file
  when (old /= new) $ do
    BS.writeFile file new
    assertFailure "it was out of date, so we updated it"
  where file = "desktop/host/layout.json"

-- | A view as a list: the type, texts, numbers, events and children.
json :: Tree (Maybe (NodeType, Map String String)) -> String
json (Node view inside) = list
  [ foldMap (show . codeOf . fst) view
  , given show [minBound :: StrProp ..]
  , given id [minBound :: NumProp ..]
  , list []
  , list (map json inside)
  ]
  where
    given :: (Enum prop, Show prop) => (String -> String) -> [prop] -> String
    given quoted props = "{" <> intercalate ","
      [ show (show (codeOf prop)) <> ":" <> quoted value | prop <- props, Just value <- [Map.lookup (show prop) (foldMap snd view)] ] <> "}"
    codeOf :: Enum a => a -> Int
    codeOf = code

list :: [String] -> String
list values = "[" <> intercalate "," values <> "]"

-- | Each node has the choices for one widget.
type Choices = Tree [Int]

-- | Generate three screens with a number of animation frames for each. A screen
-- has nine tenths of the choices of the one before.
similar :: Gen [(Choices, Int)]
similar = do
  first <- scale (`div` 3) (liftArbitrary (resize 30 arbitrary))
  second <- change first
  third <- change second
  zip [first, second, third] <$> vectorOf 3 (choose (0, 3))
  where change = traverse (traverse (\choice -> frequency [(9, pure choice), (1, arbitrary)]))

sameAsFresh :: Platform -> [(Choices, Int)] -> Property
sameAsFresh platform choices = counterexample (unlines (map show screens)) $ ioProperty $ do
  (over, left) <- shownAfter platform True screens
  (fresh, _) <- shownAfter platform False (drop (length screens - 1) screens)
  pure $ conjoin
    [ seen over === seen fresh
    , counterexample "an animation didn't end" (not (vsAnimating over))
    , counterexample "another render of the same screen changed something" (not (vsRestless left))
    , counterexample "the app changed a view that was gone" (not (vsMissed left))
    , counterexample "views that are gone from the screen still exist" (length (vsAll left) === 1)
    ]
  where screens = [(widget False choice, frames) | (choice, frames) <- choices]

-- | Get the views of an app after it showed these screens, with a number of
-- animation frames for each. The second result is what is left when the app shows
-- only a text.
shownAfter :: Platform -> Bool -> [(Widget, Int)] -> IO (Views, Views)
shownAfter platform scrolling screens = do
  reset platform
  current <- newIORef (text "")
  app <- makeSimpleApp (\_ -> readIORef current)
  withAppContext app $ \ctx -> do
    dismiss <- Int32.toCInt . actionId . acDismissAction <$> derefAppContext ctx
    let showing (screen, frames) = do
          writeIORef current screen
          haskellOnUIEvent ctx dismiss
          display platform ctx scrolling frames
    mapM_ showing screens
    -- All animations end within these frames.
    display platform ctx False 3
    (,) <$> readIORef platform <* showing (text "", 3) <*> readIORef platform

widget :: Bool -> Choices -> Widget
widget inList (Node choices inside) = (`evalState` choices) $ do
  core <- if null inside then leaf else oneOf leaf $
    [Stack <$> children, Column <$> settings, Row <$> settings]
    -- Lists don't work in other lists.
    <> [LazyColumn <$> list | not inList]
  around core
  where
    children = items (map (widget inList) inside)
    settings = LayoutSettings <$> children <*> flag
    list = LazyConfig <$> items (map (widget True) inside) <*> flag <*> pick Nothing [Just (OnScroll 1), Just (OnScroll 2)]
      <*> (Jump 0 <$> pick Nothing [Just 0, Just 2])

-- | Use the choices from the first to the last. After that, we take the first option.
type Choose = State [Int]

pick :: a -> [a] -> Choose a
pick first others = state $ \case
  []               -> (first, [])
  choice : choices -> (fromMaybe first (listToMaybe (drop (choice `mod` (1 + length others)) (first : others))), choices)

oneOf :: Choose a -> [Choose a] -> Choose a
oneOf first = join . pick first

items :: [Widget] -> Choose [LayoutItem]
items widgets = do
  keys <- pick (repeat Nothing) $ cycle [Nothing, Just (WidgetKey 0)]
    : map (map (Just . WidgetKey)) [[0 ..], [1 ..], [3, 2, 1, 0] <> [4 ..], [0, 2, 1] <> [3 ..]]
  gone <- pick (-1) [0 .. 3]
  pure [LayoutItem key inside | (n, key, inside) <- zip3 [0 :: Int ..] keys widgets, n /= gone]

-- | Put some wrappers around a widget in any order.
around :: Widget -> Choose Widget
around core = oneOf (pure core) $
  map (const (pure core)) wrappers <> [wrapper <*> pure core >>= around | wrapper <- wrappers]
  where
    wrappers =
      [ Styled <$> style
      , Labelled <$> word
      , Covered <$> flag
      , Hidden <$> flag
      , Tappable <$> action
      , LongPressable <$> action
      , Swipeable <$> action
      , Animated <$> animation
      ]

-- | Some keyframes set a field that the others don't have.
animation :: Choose AnimatedConfig
animation = do
  config <- linearAnimation 1 <$> frame <*> frame
  count <- pick 2 [1, 0]
  pure config { anKeyframes = take count (anKeyframes config) }
  where frame = pick defaultStyle [defaultStyle { wsTranslateX = Just 1 }, defaultStyle { wsTranslateX = Just 9, wsMargin = Just 4 }]

leaf :: Choose Widget
leaf = oneOf (Text <$> (TextConfig <$> word <*> font <*> colour))
  [ Button <$> (ButtonConfig <$> word <*> action <*> font <*> colour <*> pick Primary [Secondary ..] <*> flag)
  , TextInput <$> (TextInputConfig <$> pick InputText [InputNumber, InputMultiline, InputPassword, InputAddress]
      <*> word <*> word <*> word <*> (OnChange <$> number) <*> font <*> colour <*> flag)
  , Switch <$> (SwitchConfig <$> flag <*> action)
  , Badge <$> (BadgeConfig <$> pick 0 [1, 2] <*> flag)
  , Image <$> (ImageConfig <$> oneOf (pure (ImageResource (ResourceName "icon")))
      [ImageIcon (ResourceName "icon") <$> pick (Color 255 0 0 255) [Color 0 0 255 255], pure (ImageData "png"), pure (ImageFile "a.png"), pure (ImageStream "call")]
      <*> pick ScaleFit [ScaleFill, ScaleNone])
  , WebView <$> (WebViewConfig <$> word <*> (Just <$> action))
  , MapView <$> (MapViewConfig <$> pick 1 [2] <*> pure 3 <*> pure 4 <*> flag <*> (Just . OnChange <$> number))
  , pure (text (error "no text"))
  ]

flag :: Choose Bool
flag = pick False [True]

number :: Choose Int32
number = pick 0 [1, 2]

action :: Choose Action
action = Action <$> number

word :: Choose Text
word = pick "" ["a", "b"]

font :: Choose (Maybe FontConfig)
font = pick Nothing [Just (fontOfSize 12), Just (fontOfSize 20) { fontWeight = FontBold }]

colour :: Choose (Maybe Color)
colour = pick Nothing [Just (Color 255 0 0 255), Just (Color 0 0 255 255)]

style :: Choose WidgetStyle
style = do
  count <- pick 0 [1 .. 4]
  foldr ($) defaultStyle <$> replicateM count (pick (\s -> s { wsPadding = Just 8 })
    [ \s -> s { wsPaddingY = Just 4 }
    , \s -> s { wsTextAlign = Just AlignEnd }
    , \s -> s { wsBackgroundColor = Just (Color 255 0 0 255) }
    , \s -> s { wsBorderColor = Just (Color 0 0 255 255) }
    , \s -> s { wsTranslateX = Just 3 }
    , \s -> s { wsTranslateY = Just 3 }
    , \s -> s { wsWidth = Just 100 }
    , \s -> s { wsHeight = Just 50 }
    , \s -> s { wsWeight = Just 1 }
    , \s -> s { wsAlignSelf = Just SelfEnd }
    , \s -> s { wsMargin = Just 2 }
    , \s -> s { wsMaxWidth = Just 300 }
    , \s -> s { wsMaxLines = Just 1 }
    , \s -> s { wsCorners = Just (rounded 8) }
    , \s -> s { wsCorners = Just (Corners 1 2 3 4) }
    , \s -> s { wsTouchPassthrough = Just True }
    , \s -> s { wsTouchPassthrough = Just False }
    ])
