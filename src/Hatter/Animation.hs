{-# LANGUAGE ForeignFunctionInterface #-}
{-# LANGUAGE ImportQualifiedPost #-}
-- | Core animation engine for the @Animated@ widget wrapper.
--
-- Manages a registry of active tweens keyed by native node ID.
-- When a property change is detected on an 'Animated' child,
-- the render engine registers a tween here.  The platform frame
-- loop calls 'dispatchAnimationFrame' each vsync, which iterates
-- tweens, computes keyframe-interpolated progress, applies values
-- to native nodes, and removes completed tweens.
module Hatter.Animation
  ( AnimationState(..)
  , ActiveTween(..)
  , newAnimationState
  , registerTween
  , animate
  , cancelTween
  , dispatchAnimationFrame
  , endAnimations
  , bracketKeyframes
  -- Re-exported for tests
  , stopLoop
  )
where

import Control.Monad (unless, when)
import Data.Fixed (Fixed, E6)
import Data.IORef (IORef, newIORef, readIORef, writeIORef, modifyIORef')
import Data.Int (Int32)
import Data.IntMap.Strict (IntMap)
import Data.IntMap.Strict qualified as IntMap
import Data.List (sortOn)
import Data.Maybe (isJust)
import Data.Time.Clock (NominalDiffTime)
import Foreign.Ptr (Ptr)
import Unwitch.Convert.Int32 qualified as Int32
import Hatter.Requests (Context)
import Hatter.Style (NodeStyle(..), setFrameStyle)
import Hatter.Widget
  ( AnimatedConfig(..)
  , Keyframe(..)
  , Widget
  , WidgetStyle(..)
  , defaultStyle
  , lerpStyle
  , unKeyframeAt
  )

-- | A single active tween, animating one native node through keyframes.
data ActiveTween = ActiveTween
  { atStartTime  :: Maybe Double
    -- ^ Timestamp (ms) of the first frame; set lazily on first dispatch.
  , atKeyframes  :: [Keyframe]
    -- ^ Keyframes sorted by 'kfAt'.
  , atStyle      :: NodeStyle
    -- ^ The style of the native node to apply interpolated properties to.
  , atDuration   :: NominalDiffTime
    -- ^ Total duration.
  }

-- | Mutable state for the animation engine.
data AnimationState = AnimationState
  { ansTweens     :: IORef (IntMap ActiveTween)
    -- ^ Active tweens, keyed by native node ID.
  , ansLoopActive :: IORef Bool
    -- ^ Whether the platform frame loop is currently running.
  , ansContext    :: Context
  }

-- | Create a fresh 'AnimationState' with no active tweens.
newAnimationState :: Context -> IO AnimationState
newAnimationState app = do
  tweens     <- newIORef IntMap.empty
  loopActive <- newIORef False
  pure AnimationState
    { ansTweens     = tweens
    , ansLoopActive = loopActive
    , ansContext    = app
    }

-- | Show the animation of a node. We start over if the animated widget changed.
-- Otherwise, the animation goes on. The node keeps the last keyframe.
animate :: AnimationState -> NodeStyle -> Maybe (AnimatedConfig, Widget) -> Maybe (AnimatedConfig, Widget) -> IO ()
animate animState style old new
  | fmap snd old /= fmap snd new = do
      setProgress tween 0
      if length (atKeyframes tween) >= 2
        then registerTween animState tween
        else cancelTween animState (nsNode style)
  | isJust new = do
      playing <- IntMap.member (Int32.toInt (nsNode style)) <$> readIORef (ansTweens animState)
      unless playing $ setProgress tween 1
  | otherwise = pure ()
  where
    tween = ActiveTween
      { atStartTime  = Nothing
      , atKeyframes  = sortOn kfAt (foldMap (anKeyframes . fst) new)
      , atStyle      = style
      , atDuration   = maybe 0 (anDuration . fst) new
      }

-- | Register a tween with keyframes for a native node.
-- If a tween already exists for this node ID, it is replaced.
-- Starts the platform frame loop if not already running.
registerTween :: AnimationState -> ActiveTween -> IO ()
registerTween animState tween = do
  modifyIORef' (ansTweens animState) (IntMap.insert (Int32.toInt (nsNode (atStyle tween))) tween)
  ensureLoopStarted animState

-- | Stop the animation of a node.
cancelTween :: AnimationState -> Int32 -> IO ()
cancelTween animState nodeId = modifyIORef' (ansTweens animState) (IntMap.delete (Int32.toInt nodeId))

-- | Start the platform animation loop if not already active.
ensureLoopStarted :: AnimationState -> IO ()
ensureLoopStarted animState = do
  active <- readIORef (ansLoopActive animState)
  unless active $ do
    writeIORef (ansLoopActive animState) True
    c_animationStartLoop =<< readIORef (ansContext animState)

-- | Stop the platform animation loop.
stopLoop :: AnimationState -> IO ()
stopLoop animState = do
  writeIORef (ansLoopActive animState) False
  c_animationStopLoop

-- | Process one animation frame.  Called by the FFI entry point
-- @haskellOnAnimationFrame@ each vsync.  Iterates all active tweens,
-- computes keyframe-interpolated progress, applies values, and
-- removes completed tweens.  Stops the loop when no tweens remain.
dispatchAnimationFrame :: AnimationState -> Double -> IO ()
dispatchAnimationFrame animState timestampMs = do
  tweens <- readIORef (ansTweens animState)
  if IntMap.null tweens
    then stopLoop animState
    else do
      -- Process each tween, collecting those that are still active
      remaining <- IntMap.traverseWithKey (processTween timestampMs) tweens
      let activeTweens = IntMap.mapMaybe id remaining
      writeIORef (ansTweens animState) activeTweens
      when (IntMap.null activeTweens) $ stopLoop animState

-- | Show the last keyframe of each active tween and remove all tweens.
endAnimations :: AnimationState -> IO ()
endAnimations animState = do
  tweens <- readIORef (ansTweens animState)
  mapM_ (`setProgress` 1) tweens
  writeIORef (ansTweens animState) IntMap.empty
  stopLoop animState

-- | Process a single tween for the current frame.
-- Returns 'Nothing' if the tween is complete, 'Just tween' if still active.
processTween :: Double -> IntMap.Key -> ActiveTween -> IO (Maybe ActiveTween)
processTween timestampMs _key tween = do
  let startTime = case atStartTime tween of
        Just t  -> t
        Nothing -> timestampMs
      updatedTween = tween { atStartTime = Just startTime }
      elapsed = timestampMs - startTime
      durationMs = realToFrac (atDuration updatedTween) * 1000.0 :: Double
      rawProgress = if durationMs <= 0
                    then 1.0
                    else min 1.0 (elapsed / durationMs)
  setProgress updatedTween rawProgress
  if rawProgress >= 1.0
    then pure Nothing
    else pure (Just updatedTween)

-- | Find the two bracketing keyframes for a given progress value and
-- compute the local segment progress between them.
--
-- Returns @(fromStyle, toStyle, segmentProgress)@.
bracketKeyframes :: [Keyframe] -> Double -> (WidgetStyle, WidgetStyle, Double)
bracketKeyframes [] _progress = (defaultStyle, defaultStyle, 0.0)
bracketKeyframes [single] _progress = (kfStyle single, kfStyle single, 0.0)
bracketKeyframes sortedKeyframes progress =
  let progressFixed = realToFrac progress :: Fixed E6
      (firstKf : _) = sortedKeyframes
      lastKf = case reverse sortedKeyframes of
        (x:_) -> x
        []    -> firstKf  -- unreachable: sortedKeyframes is non-empty
  in if progressFixed <= unKeyframeAt (kfAt firstKf)
     then (kfStyle firstKf, kfStyle firstKf, 0.0)
     else if progressFixed >= unKeyframeAt (kfAt lastKf)
     then (kfStyle lastKf, kfStyle lastKf, 0.0)
     else findBracket sortedKeyframes progressFixed
  where
    -- | Find the adjacent keyframe pair that brackets the progress.
    findBracket :: [Keyframe] -> Fixed E6 -> (WidgetStyle, WidgetStyle, Double)
    findBracket (fromKf : toKf : rest) progressVal
      | progressVal < unKeyframeAt (kfAt toKf) =
          let fromAt = realToFrac (unKeyframeAt (kfAt fromKf)) :: Double
              toAt   = realToFrac (unKeyframeAt (kfAt toKf)) :: Double
              segProgress = if toAt == fromAt
                            then 0.0
                            else (realToFrac progressVal - fromAt) / (toAt - fromAt)
          in (kfStyle fromKf, kfStyle toKf, segProgress)
      | otherwise = findBracket (toKf : rest) progressVal
    findBracket [singleKf] _progressVal = (kfStyle singleKf, kfStyle singleKf, 0.0)
    findBracket [] _progressVal = (defaultStyle, defaultStyle, 0.0)


-- | Interpolate keyframes and apply the result to the native node.
setProgress :: ActiveTween -> Double -> IO ()
setProgress tween progress = do
  let (fromStyle, toStyle, segmentProgress) = bracketKeyframes (atKeyframes tween) progress
  setFrameStyle (atStyle tween) (lerpStyle segmentProgress fromStyle toStyle)

-- | FFI imports for the C animation bridge.
foreign import ccall "animation_start_loop" c_animationStartLoop :: Ptr () -> IO ()
foreign import ccall "animation_stop_loop"  c_animationStopLoop  :: IO ()
