{-# LANGUAGE ImportQualifiedPost #-}
-- | Tests for the animation engine: keyframes, interpolation,
-- tween registration, and the Animated widget diff behaviour.
module Test.AnimationTests (animationTests) where

import Data.Fixed (Fixed, E6)
import Data.IORef (newIORef, readIORef, writeIORef)
import Data.IntMap.Strict qualified as IntMap
import Data.List (isInfixOf)
import Data.Maybe (listToMaybe)
import Foreign.Ptr (nullPtr)
import Test.Tasty
import Test.Tasty.HUnit

import Hatter
  ( AnimatedConfig(..)
  , Keyframe(..)
  , KeyframeAt
  , andThen
  , easeInAnimation
  , easeInOutAnimation
  , easeOutAnimation
  , linearAnimation
  , lerpStyle
  , mkKeyframeAt
  , unKeyframeAt
  , newActionState
  )
import Hatter.Animation
  ( ActiveTween(..)
  , AnimationState(..)
  , bracketKeyframes
  , dispatchAnimationFrame
  , newAnimationState
  , registerTween
  )
import Hatter.Node (Node(..), unwrap)
import Hatter.Render (RenderState(..), RenderedNode(..), newRenderState, renderWidget)
import Hatter.Style (newNodeStyle)
import Test.Helpers (callsFor, captureStderr)
import Hatter.Widget
  ( Color(..)
  , LayoutSettings(..)
  , Widget(..)
  , WidgetStyle(..)
  , TextConfig(..)
  , column
  , defaultStyle
  , interpolateColor
  , item
  , keyedItem
  , lerpWord8
  , text
  )

animationTests :: TestTree
animationTests = testGroup "Animation"
  [ keyframeAtTests
  , interpolationTests
  , colorInterpolationTests
  , keyframeBracketingTests
  , tweenRegistryTests
  , animatedWidgetRenderTests
  , containerTests
  , firstRenderAnimationTests
  , smartConstructorTests
  ]

-- | Unsafely create a KeyframeAt for test convenience.
unsafeKfAt :: Rational -> KeyframeAt
unsafeKfAt value = case mkKeyframeAt (fromRational value) of
  Just kfAt -> kfAt
  Nothing   -> error ("Invalid keyframe position: " ++ show value)

-- | Make a simple 2-keyframe AnimatedConfig for tests.
twoKeyframeConfig :: Double -> WidgetStyle -> WidgetStyle -> AnimatedConfig
twoKeyframeConfig durationSec fromStyle toStyle = AnimatedConfig
  { anDuration  = realToFrac durationSec
  , anKeyframes =
      [ Keyframe (unsafeKfAt 0) fromStyle
      , Keyframe (unsafeKfAt 1) toStyle
      ]
  }

-- | Get a new renderer that thinks the platform already sends frames.
newAnimatedRender :: IO (AnimationState, RenderState)
newAnimatedRender = do
  animState <- newAnimationState =<< newIORef nullPtr
  writeIORef (ansLoopActive animState) True
  actionState <- newActionState
  (,) animState <$> newRenderState actionState animState

-- | An animation for tests that don't look at the values.
moving :: AnimatedConfig
moving = linearAnimation 0.3 defaultStyle { wsPadding = Just 0 } defaultStyle { wsPadding = Just 10 }

-- ---------------------------------------------------------------------------
-- KeyframeAt validation
-- ---------------------------------------------------------------------------

keyframeAtTests :: TestTree
keyframeAtTests = testGroup "KeyframeAt"
  [ testCase "Valid values accepted" $ do
      assertBool "0.0 is valid" (mkKeyframeAt 0 /= Nothing)
      assertBool "0.5 is valid" (mkKeyframeAt 0.5 /= Nothing)
      assertBool "1.0 is valid" (mkKeyframeAt 1 /= Nothing)
  , testCase "Invalid values rejected" $ do
      mkKeyframeAt (-0.1) @?= Nothing
      mkKeyframeAt 1.1 @?= Nothing
      mkKeyframeAt 2.0 @?= Nothing
  , testCase "unKeyframeAt round-trips" $ do
      fmap unKeyframeAt (mkKeyframeAt 0.5) @?= Just (0.5 :: Fixed E6)
  ]

-- ---------------------------------------------------------------------------
-- Interpolation
-- ---------------------------------------------------------------------------

interpolationTests :: TestTree
interpolationTests = testGroup "Interpolation"
  [ testCase "lerpWord8 boundaries" $ do
      lerpWord8 0 255 0.0 @?= 0
      lerpWord8 0 255 1.0 @?= 255
  , testCase "lerpWord8 midpoint" $
      lerpWord8 0 200 0.5 @?= 100
  ]

-- ---------------------------------------------------------------------------
-- Color interpolation
-- ---------------------------------------------------------------------------

colorInterpolationTests :: TestTree
colorInterpolationTests = testGroup "Color interpolation"
  [ testCase "Red to blue midpoint" $ do
      let red  = Color 255 0 0 255
          blue = Color 0 0 255 255
          mid  = interpolateColor red blue 0.5
      colorRed mid   @?= 128
      colorGreen mid @?= 0
      colorBlue mid  @?= 128
      colorAlpha mid @?= 255
  , testCase "Boundaries" $ do
      let from = Color 100 50 200 128
          to   = Color 200 100 50 255
      interpolateColor from to 0.0 @?= from
      interpolateColor from to 1.0 @?= to
  ]

-- ---------------------------------------------------------------------------
-- Keyframe bracketing
-- ---------------------------------------------------------------------------

keyframeBracketingTests :: TestTree
keyframeBracketingTests = testGroup "Keyframe bracketing"
  [ testCase "2-point bracket at start" $ do
      let kfs = [ Keyframe (unsafeKfAt 0) (defaultStyle { wsPadding = Just 0 })
                , Keyframe (unsafeKfAt 1) (defaultStyle { wsPadding = Just 100 })
                ]
          (fromStyle, _toStyle, segProgress) = bracketKeyframes kfs 0.0
      wsPadding fromStyle @?= Just 0
      assertBool "segProgress at start is 0" (segProgress == 0.0)
  , testCase "2-point bracket at end" $ do
      let kfs = [ Keyframe (unsafeKfAt 0) (defaultStyle { wsPadding = Just 0 })
                , Keyframe (unsafeKfAt 1) (defaultStyle { wsPadding = Just 100 })
                ]
          (fromStyle, _toStyle, segProgress) = bracketKeyframes kfs 1.0
      wsPadding fromStyle @?= Just 100
      assertBool "segProgress at end is 0 (clamped)" (segProgress == 0.0)
  , testCase "2-point bracket at midpoint" $ do
      let kfs = [ Keyframe (unsafeKfAt 0) (defaultStyle { wsPadding = Just 0 })
                , Keyframe (unsafeKfAt 1) (defaultStyle { wsPadding = Just 100 })
                ]
          (fromStyle, toStyle, segProgress) = bracketKeyframes kfs 0.5
      wsPadding fromStyle @?= Just 0
      wsPadding toStyle @?= Just 100
      assertBool "segProgress at 0.5 is 0.5" (abs (segProgress - 0.5) < 0.001)
  , testCase "3-point bracket in first segment" $ do
      let kfs = [ Keyframe (unsafeKfAt 0) (defaultStyle { wsTranslateX = Just 0 })
                , Keyframe (unsafeKfAt 0.5) (defaultStyle { wsTranslateX = Just 200 })
                , Keyframe (unsafeKfAt 1) (defaultStyle { wsTranslateX = Just 200 })
                ]
          (fromStyle, toStyle, segProgress) = bracketKeyframes kfs 0.25
      wsTranslateX fromStyle @?= Just 0
      wsTranslateX toStyle @?= Just 200
      assertBool "segProgress at 0.25 in [0,0.5] segment is 0.5" (abs (segProgress - 0.5) < 0.001)
  , testCase "3-point bracket in second segment" $ do
      let kfs = [ Keyframe (unsafeKfAt 0) (defaultStyle { wsTranslateY = Just 0 })
                , Keyframe (unsafeKfAt 0.5) (defaultStyle { wsTranslateY = Just 100 })
                , Keyframe (unsafeKfAt 1) (defaultStyle { wsTranslateY = Just 0 })
                ]
          (fromStyle, toStyle, segProgress) = bracketKeyframes kfs 0.75
      wsTranslateY fromStyle @?= Just 100
      wsTranslateY toStyle @?= Just 0
      assertBool "segProgress at 0.75 in [0.5,1.0] segment is 0.5" (abs (segProgress - 0.5) < 0.001)
  , testCase "Progress before first keyframe clamps to first" $ do
      let kfs = [ Keyframe (unsafeKfAt 0.2) (defaultStyle { wsPadding = Just 10 })
                , Keyframe (unsafeKfAt 0.8) (defaultStyle { wsPadding = Just 50 })
                ]
          (fromStyle, _toStyle, segProgress) = bracketKeyframes kfs 0.0
      wsPadding fromStyle @?= Just 10
      segProgress @?= 0.0
  , testCase "Empty keyframes returns default" $ do
      let (fromStyle, _toStyle, segProgress) = bracketKeyframes [] 0.5
      wsPadding fromStyle @?= Nothing
      segProgress @?= 0.0
  ]

-- ---------------------------------------------------------------------------
-- Tween registry
-- ---------------------------------------------------------------------------

tweenRegistryTests :: TestTree
tweenRegistryTests = testGroup "Tween registry"
  [ testCase "Register and dispatch tween" $ do
      animState <- newAnimationState =<< newIORef nullPtr
      writeIORef (ansLoopActive animState) True
      style <- newNodeStyle 42
      let keyframes =
            [ Keyframe (unsafeKfAt 0) (defaultStyle { wsPadding = Just 0 })
            , Keyframe (unsafeKfAt 1) (defaultStyle { wsPadding = Just 100 })
            ]
      registerTween animState (ActiveTween Nothing keyframes style 0.5)
      tweens <- readIORef (ansTweens animState)
      assertBool "Tween should be registered" (not (IntMap.null tweens))
  , testCase "Completed tween is removed" $ do
      animState <- newAnimationState =<< newIORef nullPtr
      writeIORef (ansLoopActive animState) True
      style <- newNodeStyle 1
      let keyframes =
            [ Keyframe (unsafeKfAt 0) (defaultStyle { wsPadding = Just 0 })
            , Keyframe (unsafeKfAt 1) (defaultStyle { wsPadding = Just 100 })
            ]
          tween = ActiveTween
            { atStartTime  = Just 0.0
            , atKeyframes  = keyframes
            , atStyle      = style
            , atDuration   = 0.1  -- 100ms
            }
      writeIORef (ansTweens animState) (IntMap.singleton 1 tween)
      -- Dispatch at t=200 (past 100ms duration) — tween should complete
      dispatchAnimationFrame animState 200.0
      tweens <- readIORef (ansTweens animState)
      assertBool "Tween should be removed after completion" (IntMap.null tweens)
      loopActive <- readIORef (ansLoopActive animState)
      assertBool "Loop should be stopped" (not loopActive)
  , testCase "a frame sets every field the style animates" $ do
      animState <- newAnimationState =<< newIORef nullPtr
      style <- newNodeStyle 7
      let tween = ActiveTween
            { atStartTime  = Just 0
            , atKeyframes  =
                [ Keyframe (unsafeKfAt 0) defaultStyle { wsWeight = Just 1 }
                , Keyframe (unsafeKfAt 1) defaultStyle { wsWeight = Just 3 }
                ]
            , atStyle      = style
            , atDuration   = 1
            }
      writeIORef (ansTweens animState) (IntMap.singleton 7 tween)
      ((), out) <- captureStderr (dispatchAnimationFrame animState 500)
      -- The weight, halfway.
      assertBool out ("setNumProp(node=7, prop=15, value=2.00)" `isInfixOf` out)
  ]

-- ---------------------------------------------------------------------------
-- Animated widget rendering
-- ---------------------------------------------------------------------------

animatedWidgetRenderTests :: TestTree
animatedWidgetRenderTests = testGroup "Animated widget rendering"
  [ testCase "Toggle-back registers tween after animation completes" $ do
      (animState, rs) <- newAnimatedRender
      let configA = twoKeyframeConfig 0.5
                      (defaultStyle { wsPadding = Just 0 })
                      (defaultStyle { wsPadding = Just 10 })
          configB = twoKeyframeConfig 0.5
                      (defaultStyle { wsPadding = Just 0 })
                      (defaultStyle { wsPadding = Just 50 })
          styledA = Styled (defaultStyle { wsPadding = Just 10 }) (Text TextConfig { tcLabel = "x", tcFontConfig = Nothing, tcTextColor = Nothing })
          styledB = Styled (defaultStyle { wsPadding = Just 50 }) (Text TextConfig { tcLabel = "x", tcFontConfig = Nothing, tcTextColor = Nothing })
          widgetA = Animated configA styledA
          widgetB = Animated configB styledB

      -- Render 1: initial state
      renderWidget rs widgetA
      tweensAfter1 <- readIORef (ansTweens animState)
      assertBool "Tween registered after first render" (not (IntMap.null tweensAfter1))

      -- Render 2: change
      renderWidget rs widgetB
      tweensAfter2 <- readIORef (ansTweens animState)
      assertBool "Tween registered after change" (not (IntMap.null tweensAfter2))

      -- Complete the animation
      dispatchAnimationFrame animState 0.0
      dispatchAnimationFrame animState 1000.0
      tweensAfterDispatch <- readIORef (ansTweens animState)
      assertBool "Tween completed after dispatch" (IntMap.null tweensAfterDispatch)

      -- Render 3: toggle back — tween MUST be registered again
      writeIORef (ansLoopActive animState) True
      renderWidget rs widgetA
      tweensAfter3 <- readIORef (ansTweens animState)
      assertBool "Tween registered after toggle-back" (not (IntMap.null tweensAfter3))
  , testCase "an animation wins over the styles around it and in it" $ do
      (animState, rs) <- newAnimatedRender
      let styled padding = Styled defaultStyle { wsPadding = Just padding }
      renderWidget rs (styled 5 (Animated moving (styled 6 (text "a"))))
      Just tree <- readIORef (rsRenderedTree rs)
      mapM_ (dispatchAnimationFrame animState) [0, 300]
      ((), around) <- captureStderr (renderWidget rs (styled 7 (Animated moving (styled 6 (text "a")))))
      callsFor (renderedNodeId tree) around @?= []
  , testCase "An animation around a column ends, though each frame renders again" $ do
      animState <- newAnimationState =<< newIORef nullPtr
      actionState <- newActionState
      rs <- newRenderState actionState animState
      let config = twoKeyframeConfig 0.3 defaultStyle { wsPadding = Just 0 } defaultStyle { wsPadding = Just 10 }
          inside label = [Styled defaultStyle { wsPadding = Just 10 } (text label), Animated config (text label)]
          screen label = column [Animated config (column (inside label))]
          ends label = do
            writeIORef (ansLoopActive animState) True
            renderWidget rs (screen label)
            mapM_ (\at -> dispatchAnimationFrame animState at >> renderWidget rs (screen label)) [0, 100, 300]
            readIORef (ansTweens animState) >>= assertBool "should have ended" . IntMap.null
      ends "a"
      ((), changes) <- captureStderr (ends "b")
      assertBool "should show the new text" ("value=\"b\"" `isInfixOf` changes)
  ]

-- ---------------------------------------------------------------------------
-- Animated containers
-- ---------------------------------------------------------------------------

containerTests :: TestTree
containerTests = testGroup "Animated containers"
  [ testCase "an animation around a container is one around each child" $ do
      let children = [item (text "a"), keyedItem 7 (text "b")]
          animated = [item (Animated moving (text "a")), keyedItem 7 (Animated moving (text "b"))]
          inside = nodeWidget . unwrap . Animated moving
      inside (Column (LayoutSettings children True)) @?= Column (LayoutSettings animated True)
      inside (Row (LayoutSettings children False)) @?= Row (LayoutSettings animated False)
      inside (Stack children) @?= Stack animated
  , testCase "the innermost animation wins" $ do
      let innermost = nodeAnimation . unwrap
          slow = Animated moving { anDuration = 9 }
      innermost (slow (Animated moving (text "a"))) @?= Just (moving, text "a")
      innermost (slow (Styled defaultStyle (Animated moving (text "a")))) @?= Just (moving, text "a")
      nodeWidget (unwrap (slow (Animated moving (column [text "a"])))) @?= column [Animated moving (text "a")]
  , testCase "an animation around a column animates its children" $ do
      (animState, rs) <- newAnimatedRender
      renderWidget rs (Animated moving (column [text "a", text "b"]))
      tree <- readIORef (rsRenderedTree rs)
      tweens <- readIORef (ansTweens animState)
      IntMap.keys tweens @?= map (fromIntegral . renderedNodeId . snd) (foldMap renderedChildren tree)
  ]

-- ---------------------------------------------------------------------------
-- First-render animation
-- ---------------------------------------------------------------------------

firstRenderAnimationTests :: TestTree
firstRenderAnimationTests = testGroup "First-render animation"
  [ testCase "Animated with 2 keyframes registers tween on first render" $ do
      (animState, rs) <- newAnimatedRender
      let config = twoKeyframeConfig 1.2
                     (defaultStyle { wsTranslateX = Just 0, wsTranslateY = Just 0 })
                     (defaultStyle { wsTranslateX = Just 120, wsTranslateY = Just 50 })
          style = defaultStyle { wsTranslateX = Just 120, wsTranslateY = Just 50 }
          child = Text TextConfig { tcLabel = "*", tcFontConfig = Nothing, tcTextColor = Nothing }
          widget = Animated config (Styled style child)
      renderWidget rs widget
      tweens <- readIORef (ansTweens animState)
      assertBool "Tween registered on first render for translate" (not (IntMap.null tweens))
  , testCase "Animated with 1 keyframe has no tween on first render" $ do
      animState <- newAnimationState =<< newIORef nullPtr
      actionState <- newActionState
      rs <- newRenderState actionState animState
      let config = AnimatedConfig
            { anDuration = 0.3
            , anKeyframes = [Keyframe (unsafeKfAt 0) (defaultStyle { wsPadding = Just 10 })]
            }
          widget = Animated config
                     (Text TextConfig { tcLabel = "hello", tcFontConfig = Nothing, tcTextColor = Nothing })
      renderWidget rs widget
      tweens <- readIORef (ansTweens animState)
      assertBool "No tween for single keyframe" (IntMap.null tweens)
  , testCase "Animated with empty keyframes has no tween" $ do
      animState <- newAnimationState =<< newIORef nullPtr
      actionState <- newActionState
      rs <- newRenderState actionState animState
      let config = AnimatedConfig { anDuration = 0.3, anKeyframes = [] }
          widget = Animated config
                     (Text TextConfig { tcLabel = "hello", tcFontConfig = Nothing, tcTextColor = Nothing })
      renderWidget rs widget
      tweens <- readIORef (ansTweens animState)
      assertBool "No tween for empty keyframes" (IntMap.null tweens)
  ]

-- ---------------------------------------------------------------------------
-- Smart constructors
-- ---------------------------------------------------------------------------

smartConstructorTests :: TestTree
smartConstructorTests = testGroup "Smart constructors"
  [ testCase "linearAnimation produces 2 keyframes at 0 and 1" $ do
      let cfg = linearAnimation 0.5
                  (defaultStyle { wsPadding = Just 0 })
                  (defaultStyle { wsPadding = Just 100 })
      length (anKeyframes cfg) @?= 2
      anDuration cfg @?= 0.5
      map (unKeyframeAt . kfAt) (anKeyframes cfg) @?= [0, 1]
      map (wsPadding . kfStyle) (anKeyframes cfg) @?= [Just 0, Just 100]
  , testCase "easeInAnimation produces 5 keyframes" $ do
      let cfg = easeInAnimation 1.0
                  (defaultStyle { wsTranslateX = Just 0 })
                  (defaultStyle { wsTranslateX = Just 100 })
      length (anKeyframes cfg) @?= 5
      anDuration cfg @?= 1.0
      -- First keyframe should be at 0 with from-style
      fmap (unKeyframeAt . kfAt) (listToMaybe (anKeyframes cfg)) @?= Just 0
      fmap (wsTranslateX . kfStyle) (listToMaybe (anKeyframes cfg)) @?= Just (Just 0)
      -- Midpoint should be < 50 (ease-in is slow at start)
      let midKf = anKeyframes cfg !! 2
      case wsTranslateX (kfStyle midKf) of
        Just midVal -> assertBool "ease-in midpoint < 50" (midVal < 50)
        Nothing     -> assertFailure "midpoint should have translateX"
  , testCase "easeOutAnimation midpoint > 50" $ do
      let cfg = easeOutAnimation 1.0
                  (defaultStyle { wsTranslateX = Just 0 })
                  (defaultStyle { wsTranslateX = Just 100 })
      let midKf = anKeyframes cfg !! 2
      case wsTranslateX (kfStyle midKf) of
        Just midVal -> assertBool "ease-out midpoint > 50" (midVal > 50)
        Nothing     -> assertFailure "midpoint should have translateX"
  , testCase "easeInOutAnimation endpoints match from/to" $ do
      let from = defaultStyle { wsPadding = Just 10 }
          to   = defaultStyle { wsPadding = Just 90 }
          cfg  = easeInOutAnimation 0.8 from to
          kfs  = anKeyframes cfg
      map (wsPadding . kfStyle) (take 1 kfs) @?= [Just 10]
      map (wsPadding . kfStyle) (take 1 (reverse kfs)) @?= [Just 90]
  , testCase "andThen combines durations" $ do
      let cfgA = linearAnimation 0.3
                   (defaultStyle { wsPadding = Just 0 })
                   (defaultStyle { wsPadding = Just 50 })
          cfgB = linearAnimation 0.7
                   (defaultStyle { wsPadding = Just 50 })
                   (defaultStyle { wsPadding = Just 100 })
          combined = andThen cfgA cfgB
      anDuration combined @?= 1.0
      length (anKeyframes combined) @?= 4  -- 2 from A + 2 from B
  , testCase "andThen rescales keyframe positions correctly" $ do
      let cfgA = linearAnimation 1.0
                   (defaultStyle { wsTranslateX = Just 0 })
                   (defaultStyle { wsTranslateX = Just 100 })
          cfgB = linearAnimation 1.0
                   (defaultStyle { wsTranslateX = Just 100 })
                   (defaultStyle { wsTranslateX = Just 200 })
          combined = andThen cfgA cfgB
          positions = map (realToFrac . unKeyframeAt . kfAt) (anKeyframes combined) :: [Double]
      -- A's [0,1] maps to [0,0.5], B's [0,1] maps to [0.5,1]
      length positions @?= 4
      assertBool "First position is 0" (abs (positions !! 0) < 0.001)
      assertBool "Second position is 0.5" (abs (positions !! 1 - 0.5) < 0.001)
      assertBool "Third position is 0.5" (abs (positions !! 2 - 0.5) < 0.001)
      assertBool "Fourth position is 1.0" (abs (positions !! 3 - 1.0) < 0.001)
  , testCase "lerpStyle interpolates numeric fields" $ do
      let from = defaultStyle { wsPadding = Just 0, wsTranslateX = Just 10 }
          to   = defaultStyle { wsPadding = Just 100, wsTranslateX = Just 50 }
          mid  = lerpStyle 0.5 from to
      wsPadding mid @?= Just 50
      wsTranslateX mid @?= Just 30
  , testCase "lerpStyle at boundaries" $ do
      let from = defaultStyle { wsPadding = Just 10 }
          to   = defaultStyle { wsPadding = Just 90 }
      wsPadding (lerpStyle 0.0 from to) @?= Just 10
      wsPadding (lerpStyle 1.0 from to) @?= Just 90

  , testCase "lerpStyle interpolates widths" $ do
      let from = defaultStyle { wsWidth = Just 100 }
          to   = defaultStyle { wsWidth = Just 200 }
      wsWidth (lerpStyle 0.5 from to) @?= Just 150
  , testCase "lerpStyle interpolates colors" $ do
      let red  = Color 255 0 0 255
          blue = Color 0 0 255 255
          from = defaultStyle { wsBackgroundColor = Just red }
          to   = defaultStyle { wsBackgroundColor = Just blue }
          mid  = lerpStyle 0.5 from to
      case wsBackgroundColor mid of
        Just c  -> do
          colorRed c @?= 128
          colorBlue c @?= 128
        Nothing -> assertFailure "Expected interpolated color"
  ]
