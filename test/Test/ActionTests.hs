-- | Tests for Action/OnChange handles, Widget Eq, and incremental rendering.
module Test.ActionTests
  ( actionTests
  , widgetEqTests
  , incrementalRenderTests
  ) where

import Test.Tasty
import Test.Tasty.HUnit

import Control.Concurrent (forkIO)
import Control.Concurrent.MVar (newEmptyMVar, putMVar, readMVar, takeMVar)
import Control.Exception (ErrorCall, displayException, evaluate, try)
import Control.Monad (forM, when)
import Data.IORef (atomicModifyIORef', modifyIORef', newIORef, readIORef, writeIORef)
import Data.Int (Int32)
import Data.List (isInfixOf, nub, sort)
import Data.Map.Strict qualified as Map
import Hatter
  ( Action(..)
  , OnChange(..)
  , createAction
  , createOnChange
  , createPerKey
  , newActionState
  , runActionM
  )
import Hatter.Action (liftIO)
import Hatter.Animation (AnimationState(..))
import Hatter.Widget
  ( defaultStyle
  , InputType(..)
  , LayoutItem
  , LayoutSettings(..)
  , TextConfig(..)
  , TextInputConfig(..)
  , Widget(..)
  , WidgetStyle(..)
  , column
  , item
  , keyedItem
  , lazyColumn
  , linearAnimation
  , scrollColumn
  , text
  , button
  )
import Hatter.Render
  ( RenderState(..)
  , RenderedNode(..)
  , renderWidget
  , bindLazyRow
  , lazyItemKey
  , lazyItemShape
  )
import Test.Helpers (callsFor, captureStderr, withActions)

-- | Tests for Action/OnChange handle equality and creation.
actionTests :: TestTree
actionTests = testGroup "Action"
  [ testCase "createAction produces unique IDs" $ do
      actionState <- newActionState
      (handleA, handleB) <- runActionM actionState $ do
        hA <- createAction (pure ())
        hB <- createAction (pure ())
        pure (hA, hB)
      assertBool "different actions should have different IDs" (handleA /= handleB)

  , testCase "createOnChange produces unique IDs" $ do
      actionState <- newActionState
      (handleA, handleB) <- runActionM actionState $ do
        hA <- createOnChange (\_ -> pure ())
        hB <- createOnChange (\_ -> pure ())
        pure (hA, hB)
      assertBool "different onChange handles should have different IDs" (handleA /= handleB)

  , testCase "Action and OnChange share ID space" $ do
      actionState <- newActionState
      (actionHandle, changeHandle) <- runActionM actionState $ do
        ah <- createAction (pure ())
        ch <- createOnChange (\_ -> pure ())
        pure (ah, ch)
      assertBool "action and onChange should have different IDs"
        (actionId actionHandle /= onChangeId changeHandle)

  , testCase "a key always has the same handle, created when something needs it" $ do
      actionState <- newActionState
      created <- newIORef []
      handle <- runActionM actionState $ createPerKey (\key -> liftIO (modifyIORef' created (key :)) >> createAction (pure ()))
      let shown = map handle "abca"
      readIORef created >>= (@?= [])
      take 1 shown @?= drop 3 shown
      length (nub (map actionId shown)) @?= 3
      sort <$> readIORef created >>= (@?= "abc")

  , testCase "two threads that need the same key at once get the same handle" $ do
      actionState <- newActionState
      waiting <- newIORef (0 :: Int)
      both <- newEmptyMVar
      -- Each thread waits here until the other one has asked for the key, too.
      let meeting = do
            before <- atomicModifyIORef' waiting (\n -> (n + 1, n))
            when (before == 1) $ putMVar both ()
            readMVar both
      handle <- runActionM actionState $ createPerKey (\_ -> liftIO meeting >> createAction (pure ()))
      answers <- forM "aa" $ \key -> do
        answer <- newEmptyMVar
        answer <$ forkIO (evaluate (handle key) >>= putMVar answer)
      handles <- mapM takeMVar answers
      readIORef waiting >>= (@?= 2)
      length (nub (map actionId handles)) @?= 1
  ]

-- | Tests for Widget Eq instance (enabled by opaque handles).
widgetEqTests :: TestTree
widgetEqTests = testGroup "WidgetEq"
  [ testCase "same widget with same handle is equal" $ do
      actionState <- newActionState
      handle <- runActionM actionState $ createAction (pure ())
      let widgetA = button "tap" handle
          widgetB = button "tap" handle
      widgetA @?= widgetB

  , testCase "same widget with different handles is not equal" $ do
      actionState <- newActionState
      (handleA, handleB) <- runActionM actionState $ do
        hA <- createAction (pure ())
        hB <- createAction (pure ())
        pure (hA, hB)
      let widgetA = button "tap" handleA
          widgetB = button "tap" handleB
      assertBool "different handles means different widgets" (widgetA /= widgetB)

  , testCase "Text widgets with same content are equal" $ do
      let widgetA = Text TextConfig { tcLabel = "hello", tcFontConfig = Nothing, tcTextColor = Nothing }
          widgetB = Text TextConfig { tcLabel = "hello", tcFontConfig = Nothing, tcTextColor = Nothing }
      widgetA @?= widgetB

  , testCase "Text widgets with different content are not equal" $ do
      let widgetA = Text TextConfig { tcLabel = "hello", tcFontConfig = Nothing, tcTextColor = Nothing }
          widgetB = Text TextConfig { tcLabel = "world", tcFontConfig = Nothing, tcTextColor = Nothing }
      assertBool "different labels means different widgets" (widgetA /= widgetB)

  , testCase "Column equality is structural" $ do
      let widgetA = column [Text TextConfig { tcLabel = "a", tcFontConfig = Nothing, tcTextColor = Nothing }]
          widgetB = column [Text TextConfig { tcLabel = "a", tcFontConfig = Nothing, tcTextColor = Nothing }]
          widgetC = column [Text TextConfig { tcLabel = "b", tcFontConfig = Nothing, tcTextColor = Nothing }]
      widgetA @?= widgetB
      assertBool "different children means different Column" (widgetA /= widgetC)
  ]

-- ---------------------------------------------------------------------------
-- Incremental rendering tests
-- ---------------------------------------------------------------------------

-- | Render a column, and get the native nodes of the children.
nodesOf :: RenderState -> [LayoutItem] -> IO [Int32]
nodesOf rs children = do
  renderWidget rs (Column (LayoutSettings children False))
  map (renderedNodeId . snd) . foldMap renderedChildren <$> readIORef (rsRenderedTree rs)

field :: TextInputConfig
field = TextInputConfig
  { tiInputType = InputText, tiLabel = "", tiHint = "", tiValue = "", tiOnChange = OnChange 1
  , tiFontConfig = Nothing, tiTextColor = Nothing, tiAutoFocus = False }

incrementalRenderTests :: TestTree
incrementalRenderTests = testGroup "Incremental rendering"
  [ testCase "a node stays when only the fields of its widget change" $ do
      ((), rs) <- withActions (pure ())
      writeIORef (ansLoopActive (rsAnimationState rs)) True
      let nodeOf widget = renderWidget rs widget >> rootOf rs
          padded = Styled defaultStyle { wsPadding = Just 10 }
          moving distance = Animated (linearAnimation 1 defaultStyle defaultStyle { wsTranslateX = Just distance })
      stayed <- forM
        [ (text "a", text "a")
        , (text "a", text "b")
        , (button "a" (Action 1), button "a" (Action 2))
        , (TextInput field, TextInput field { tiValue = "80" })
        , (TextInput field, TextInput field { tiHint = "weight" })
        , (padded (text "a"), padded (text "b"))
        , (moving 1 (text "a"), moving 2 (text "a"))
        , (moving 1 (column [text "a"]), moving 1 (column [text "b"]))
        , (text "a", button "a" (Action 1))
        , (column [text "a"], scrollColumn [text "a"])
        ] $ \(old, new) -> (==) <$> nodeOf old <*> nodeOf new
      stayed @?= replicate 8 True <> [False, False]

  , testCase "children keep their nodes when others come, go or move" $ do
      ((), rs) <- withActions (pure ())
      let keyed = map (\key -> keyedItem key (text "x"))
      [a, b] <- nodesOf rs (keyed [1, 2])
      added <- nodesOf rs (keyed [1, 2, 3])
      take 2 added @?= [a, b]
      length added @?= 3
      nodesOf rs (keyed [2, 1]) >>= (@?= [b, a])
      -- We match children without keys by position.
      before <- nodesOf rs (map (item . text) ["x", "y"])
      nodesOf rs (map (item . text) ["x", "z"]) >>= (@?= before)

  , testCase "a text field keeps its view while widgets come and go around it" $ do
      ((), rs) <- withActions (pure ())
      writeIORef (ansLoopActive (rsAnimationState rs)) True
      let spaced = Styled defaultStyle { wsMargin = Just 8 }
          moving = Animated (linearAnimation 1 defaultStyle defaultStyle { wsTranslateX = Just 8 })
          nodeAfter around = renderWidget rs (around (TextInput field)) >> rootOf rs
      first <- nodeAfter id
      nodes <- mapM nodeAfter [spaced, id, moving, spaced . moving, spaced, Tappable (Action 1), Labelled "name" . Tappable (Action 1) . spaced]
      nodes @?= map (const first) nodes

  , testCase "a button gets a new view when its padding goes, because it has another one by default" $ do
      ((), rs) <- withActions (pure ())
      writeIORef (ansLoopActive (rsAnimationState rs)) True
      let padded = defaultStyle { wsPadding = Just 8 }
          -- The left and right keep the default padding.
          high = defaultStyle { wsPaddingY = Just 8 }
          nodeAfter around = renderWidget rs (around (button "go" (Action 1))) >> rootOf rs
          stays (old, new) = (==) <$> nodeAfter old <*> nodeAfter new
      mapM stays
        [ (Styled padded, id), (Animated (linearAnimation 1 padded defaultStyle), id), (Styled padded, Styled high)
        , (Styled high, Styled padded), (Styled defaultStyle { wsMargin = Just 8 }, id) ]
        >>= (@?= [False, False, False, True, True])

  , testCase "the outer one of two actions stays, also when the inner one changes" $ do
      ((), rs) <- withActions (pure ())
      let tapped inner = do
            ((), out) <- captureStderr (renderWidget rs (Tappable (Action 1) (button "go" (Action inner))))
            node <- rootOf rs
            pure [last (words call) | call <- callsFor node out, "setHandler" `isInfixOf` call]
      mapM tapped [2, 3] >>= (@?= [["callback=1)"], []])

  , testCase "inserting child at position 0 preserves keyed TextInput (issue #186)" $ do
      ((), rs) <- withActions (pure ())
      let keyed = [keyedItem 10 (TextInput field), keyedItem 20 (button "toggle" (Action 1))]
      nodes <- nodesOf rs keyed
      withBanner <- nodesOf rs (item (text "Banner") : keyed)
      drop 1 withBanner @?= nodes

  , testCase "a text field stays in place while its neighbours come and go" $ do
      ((), rs) <- withActions (pure ())
      let send = button "Send" (Action 1)
          -- Get the field's node and check if the platform moves it.
          fieldBetween before after = do
            (nodes, out) <- captureStderr (nodesOf rs (map item (before <> [TextInput field] <> after)))
            let node = nodes !! length before
            pure (node, or [("child=" <> show node <> end) `isInfixOf` out | end <- [",", ")"]])
      (first, _) <- fieldBetween [] [send]
      others <- mapM (uncurry fieldBetween)
        [ ([text "+"], [send]), ([text "+"], [column [], text "a"]), ([], [column [], text "a"])
        -- Insert a text before the field and change the button after it.
        , ([text "+"], [column [], send]) ]
      others @?= map (const (first, False)) others

  , testCase "a lazy column renders its items into the rows asked for" $ do
      ((), rs) <- withActions (pure ())
      renderWidget rs (lazyColumn (map (item . text) ["A", "B", "C"]))
      listId <- rootOf rs
      row <- bindLazyRow rs listId 0 0
      assertBool "a new row" (row /= 0)
      bindLazyRow rs listId row 2 >>= (@?= row)
      bindLazyRow rs listId row 3 >>= (@?= 0)
      bindLazyRow rs (listId + 1000) 0 0 >>= (@?= 0)
      renderWidget rs (text "D")
      bindLazyRow rs listId row 0 >>= (@?= 0)

  , testCase "a lazy column has no rows after an exception until the next render" $ do
      ((), rs) <- withActions (pure ())
      let list = lazyColumn . map (item . text)
      renderWidget rs (list ["A", "B"])
      listId <- rootOf rs
      rows <- mapM (bindLazyRow rs listId 0) [0, 1]
      failed <- try (renderWidget rs (list [error "broken", "B"]))
      either (\e -> displayException (e :: ErrorCall)) (const "") failed @?= "broken"
      mapM (\row -> bindLazyRow rs listId row 1) rows >>= (@?= [0, 0])

  , testCase "a lazy column makes only the items of its rows, also when what's around it changes" $ do
      ((), rs) <- withActions (pure ())
      let page label = column
            [ text label
            , lazyColumn [keyedItem 0 (text "A"), keyedItem 1 (errorWithoutStackTrace "made an item no row shows")]
            ]
      renderWidget rs (page "x")
      listId <- lazyIn rs
      _ <- bindLazyRow rs listId 0 0
      renderWidget rs (page "y")

  , testCase "a lazy column shows a changed item in its row, and new keys to the platform" $ do
      ((), rs) <- withActions (pure ())
      renderWidget rs (column [lazyColumn [keyedItem 0 (text "A")]])
      listId <- lazyIn rs
      _ <- bindLazyRow rs listId 0 0
      let counted = (("setNumProp(node=" ++ show listId ++ ",") `isInfixOf`)
      ((), changed) <- captureStderr (renderWidget rs (column [lazyColumn [keyedItem 0 (text "B")]]))
      assertBool "the row shows the new item" ("value=\"B\"" `isInfixOf` changed)
      assertBool "the platform isn't asked to show the items again" (not (counted changed))
      ((), added) <- captureStderr (renderWidget rs (column [lazyColumn [keyedItem 0 (text "B"), keyedItem 1 (text "C")]]))
      assertBool "the platform is told of the new item" (counted added)

  , testCase "a lazy column's items are known by their keys, else their positions" $ do
      ((), rs) <- withActions (pure ())
      let listOf items = do
            renderWidget rs (lazyColumn items)
            rootOf rs
      keyed <- listOf [keyedItem 7 (text "A"), keyedItem 9 (text "B")]
      mapM (lazyItemKey rs keyed) [0, 1] >>= (@?= [7, 9])
      plain <- listOf (map (item . text) ["A", "B"])
      lazyItemKey rs plain 1 >>= (@?= 1)

  , testCase "a lazy column's items with the same native views have one shape" $ do
      ((), rs) <- withActions (pure ())
      renderWidget rs (lazyColumn (map item
        [text "A", text "B", column [text "C"], column [text "D"], column [text "E", text "F"]]))
      list <- rootOf rs
      shapes <- mapM (lazyItemShape rs list) [0 .. 4]
      let same i j = (shapes !! i) == (shapes !! j)
      assertBool "two texts" (same 0 1)
      assertBool "two columns of a text" (same 2 3)
      assertBool "a text and a column" (not (same 0 2))
      assertBool "columns of one text and of two" (not (same 2 4))
  ]

-- | Get the native node of the whole screen.
rootOf :: RenderState -> IO Int32
rootOf rs = maybe (assertFailure "nothing is rendered") (pure . renderedNodeId) =<< readIORef (rsRenderedTree rs)

-- | Get the node of the only lazy column.
lazyIn :: RenderState -> IO Int32
lazyIn rs = readIORef (rsLists rs) >>= \lists -> case Map.keys lists of
  [nodeId] -> pure nodeId
  _        -> assertFailure "not one lazy column"
