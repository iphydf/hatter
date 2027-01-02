-- | Requests to the platform, each waiting by its number for the platform
-- to answer it, as a permission asked for or a dialog shown.
module Hatter.Requests
  ( Context
  , Requests
  , newRequests
  , context
  , request
  , answer
  , answering
  )
where

import Data.IORef (IORef, atomicModifyIORef', newIORef, readIORef)
import Data.Int (Int32)
import Data.IntMap.Strict (IntMap)
import Data.IntMap.Strict qualified as IntMap
import Data.Text (Text, pack)
import Foreign.C.Types (CInt)
import Foreign.Ptr (Ptr)
import Hatter.Lifecycle (platformLog)
import Unwitch.Convert.CInt qualified as CInt
import Unwitch.Convert.Int32 qualified as Int32

-- | The pointer to the 'Hatter.AppContext.AppContext'. We pass it to the platform
-- with every request, and get it back with the answer. All features share one
-- reference, because there is no pointer yet when we create them.
type Context = IORef (Ptr ())

-- | What waits for the answer to each request, by its number.
data Requests result = Requests
  { rqContext :: Context
  , rqWaiting :: IORef (IntMap (result -> IO ()))
  , rqNext    :: IORef Int32
  }

newRequests :: Context -> IO (Requests result)
newRequests app = Requests app <$> newIORef IntMap.empty <*> newIORef 0

-- | Get the context for a call that isn't a request.
context :: Requests result -> IO (Ptr ())
context = readIORef . rqContext

-- | Register a callback and send a request to the platform. The request gets the
-- context and a number.
request :: Requests result -> (result -> IO ()) -> (Ptr () -> CInt -> IO a) -> IO a
request requests callback send = do
  number <- atomicModifyIORef' (rqNext requests) (\next -> (next + 1, next))
  atomicModifyIORef' (rqWaiting requests)
    (\waiting -> (IntMap.insert (Int32.toInt number) callback waiting, ()))
  app <- context requests
  send app (Int32.toCInt number)

-- | Give the last answer to a request, and forget the callback. The numbers are
-- those of the request and of the answer. We log them if we don't know them.
answer :: Text -> Requests result -> CInt -> CInt -> Maybe result -> IO ()
answer who _ _ code Nothing = platformLog (who <> ": unknown code " <> pack (show code))
answer who requests number _ (Just result) = do
  callback <- atomicModifyIORef' (rqWaiting requests)
    (\waiting -> (IntMap.delete key waiting, IntMap.lookup key waiting))
  call who number result callback
  where key = CInt.toInt number

-- | Give an answer to a request, and keep the callback for more answers. A video
-- has many frames.
answering :: Text -> Requests result -> CInt -> result -> IO ()
answering who requests number result =
  call who number result . IntMap.lookup (CInt.toInt number) =<< readIORef (rqWaiting requests)

call :: Text -> CInt -> result -> Maybe (result -> IO ()) -> IO ()
call who number result = maybe (platformLog (who <> ": unknown request ID " <> pack (show number))) ($ result)
