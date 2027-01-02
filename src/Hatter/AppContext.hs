-- | Internal context type that bundles a 'MobileContext' (user callbacks)
-- with the rendering engine's state, each platform subsystem's, and the
-- view function.  Passed through the C FFI as a single
-- 'StablePtr', eliminating the need for global mutable state.
module Hatter.AppContext
  ( AppContext(..)
  , freeAppContext
  , derefAppContext
  )
where

import Control.Exception (SomeException)
import Data.IORef (IORef)
import Foreign.Ptr (Ptr, castPtr)
import Foreign.StablePtr (StablePtr, castPtrToStablePtr, deRefStablePtr, freeStablePtr)
import Hatter.Action (Action)
import Hatter.Lifecycle (MobileContext)
import Hatter.Render (RenderState)
import Hatter.Types (UserState)
import Hatter.Widget (Widget)

-- | Combines user-supplied lifecycle callbacks with the rendering engine's
-- mutable state, each platform subsystem's, and the view function.
-- One of these is created per platform bridge session.
data AppContext = AppContext
  { acMobileContext :: MobileContext
  , acRenderState   :: RenderState
  , acUserState     :: UserState
    -- ^ The state of all platform subsystems.
  , acView          :: UserState -> IO Widget
  , acShow          :: Widget -> IO ()
    -- ^ The function that shows each view.
  , acError         :: IORef (Maybe SomeException)
    -- ^ What went wrong, shown instead of the view until it's dismissed.
  , acDismissAction :: Action
    -- ^ Dismisses it.
  , acOnUi          :: IORef [IO ()]
    -- ^ Actions that wait for the UI thread. The newest is first.
  , acHidden        :: IORef Bool
    -- ^ Whether the app is hidden. We don't render then.
  }

-- | Release a pointer previously created by 'Hatter.Entry.newAppContext'.
freeAppContext :: Ptr AppContext -> IO ()
freeAppContext ptr = freeStablePtr (castPtrToStablePtr (castPtr ptr) :: StablePtr AppContext)

-- | Dereference a typed pointer back to an 'AppContext'.
derefAppContext :: Ptr AppContext -> IO AppContext
derefAppContext ptr = deRefStablePtr (castPtrToStablePtr (castPtr ptr))
