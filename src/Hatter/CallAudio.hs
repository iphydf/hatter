{-# LANGUAGE ForeignFunctionInterface #-}
-- | The audio of a call: the microphone in frames, and the other side's
-- audio played, both in the platform's voice call mode, with its echo
-- cancellation.  Any thread may call these, also while no screen is open.
-- One call's audio at a time.  A headset that connects takes the call, and
-- the screen goes dark near the ear while the earpiece plays it.
--
-- Build the app with @threadedRts@, because we record on another thread.
--
-- Samples are 16-bit, in the platform's byte order.
--
-- Without a platform's implementation, starting and stopping are logged,
-- no frames come, and what is played is dropped.
module Hatter.CallAudio
  ( CallAudio
  , CallAudioConfig (..)
  , startCallAudio
  , stopCallAudio
  , playCallAudio
  , callAudioLatency
  , CallRoute (..)
  , setCallRoute
  , CallTone (..)
  , setCallTone
  ) where

import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.ByteString.Unsafe qualified as BS
import Data.Bits (testBit)
import Data.Int (Int16)
import Foreign.C.Types (CInt(..))
import Foreign.Marshal.Utils (fromBool)
import Foreign.Ptr (FunPtr, Ptr, castPtr, freeHaskellFunPtr)
import Hatter.Lifecycle (logged)

-- | Recording and playing, until stopped.
data CallAudio = CallAudio (FunPtr FrameCallback) (FunPtr RoutesCallback)

type FrameCallback = Ptr Int16 -> CInt -> IO ()

type RoutesCallback = CInt -> CInt -> IO ()

foreign import ccall "wrapper" c_frameCallback  :: FrameCallback -> IO (FunPtr FrameCallback)
foreign import ccall "wrapper" c_routesCallback :: RoutesCallback -> IO (FunPtr RoutesCallback)

foreign import ccall "call_audio_start"   c_start
  :: CInt -> CInt -> CInt -> FunPtr FrameCallback -> FunPtr RoutesCallback -> IO ()
foreign import ccall "call_audio_stop"    c_stop    :: IO ()
foreign import ccall "call_audio_play"    c_play    :: CInt -> CInt -> Ptr Int16 -> CInt -> IO CInt
foreign import ccall "call_audio_latency" c_latency :: IO CInt
foreign import ccall "call_audio_route"   c_route   :: CInt -> IO ()
foreign import ccall "call_audio_tone"    c_tone    :: CInt -> IO ()

-- | What the phone plays outside a call's audio.
data CallTone
  = Quiet
  | Ringtone
    -- ^ A call coming in: the user's ringtone, looping, with vibration
    -- unless the phone is silent.
  | Ringback
    -- ^ A call going out, while the friend's phone rings.
  deriving (Show, Eq)

-- | Play a tone instead of the one before.
setCallTone :: CallTone -> IO ()
setCallTone tone = c_tone $ case tone of
  Quiet    -> 0
  Ringtone -> 1
  Ringback -> 2

-- | Where a call's audio goes.
data CallRoute = Earpiece | Speaker | Wired | Bluetooth
  deriving (Show, Eq, Ord, Enum, Bounded)

-- | Configuration for the audio of a call. We record one channel.
data CallAudioConfig = CallAudioConfig
  { caRate     :: Int
    -- ^ Samples per second.
  , caSamples  :: Int
    -- ^ Samples per frame.
  , caSpeaker  :: Bool
    -- ^ Use the loudspeaker, not the earpiece. If there is a headset, we use that.
  , caOnFrame  :: ByteString -> IO ()
    -- ^ We call this for each frame on the recording thread of the platform.
  , caOnRoutes :: CallRoute -> [CallRoute] -> IO ()
    -- ^ We call this with the current route and all available ones when they
    -- change. This can be on any thread, even before 'startCallAudio' returns or
    -- during 'setCallRoute', so it must not wait for a lock of their callers.
  }

-- | Start to record and to play.
startCallAudio :: CallAudioConfig -> IO CallAudio
startCallAudio config = do
  frames <- c_frameCallback $ \pcm count -> logged "A call's audio" $
    BS.packCStringLen (castPtr pcm, fromIntegral count * 2) >>= caOnFrame config
  routes <- c_routesCallback $ \route available -> logged "A call's routes" $
    caOnRoutes config (toEnum (fromIntegral route)) [r | r <- [minBound ..], testBit available (fromEnum r)]
  c_start (fromIntegral (caRate config)) (fromIntegral (caSamples config)) (fromBool (caSpeaker config)) frames routes
  pure (CallAudio frames routes)

-- | Returns once neither function is called any more.
stopCallAudio :: CallAudio -> IO ()
stopCallAudio (CallAudio frames routes) = do
  c_stop
  freeHaskellFunPtr frames
  freeHaskellFunPtr routes

-- | Play interleaved samples at the sampling rate with so many channels, as
-- they come. Returns the milliseconds of audio waiting to be played, these
-- included (0 where the platform doesn't say).
playCallAudio :: Int -> Int -> ByteString -> IO Int
playCallAudio rate channels pcm = BS.unsafeUseAsCStringLen pcm $ \(bytes, len) ->
  fromIntegral <$> c_play (fromIntegral rate) (fromIntegral channels) (castPtr bytes) (fromIntegral (len `div` 2))

-- | How long after it's played audio is heard, in milliseconds (0 until
-- the platform knows, or where it doesn't say).
callAudioLatency :: IO Int
callAudioLatency = fromIntegral <$> c_latency

-- | The route the user chooses, kept while it is there and until a
-- headset connects.
setCallRoute :: CallRoute -> IO ()
setCallRoute = c_route . fromIntegral . fromEnum
