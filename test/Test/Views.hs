-- | An in-memory platform. Tests can compare its views.
module Test.Views
  ( Platform
  , Views(vsAll, vsAnimating, vsMissed, vsRestless)
  , newPlatform
  , reset
  , display
  , seen
  ) where

import Control.Arrow ((&&&))
import Control.Monad (forM_, join, mfilter, replicateM_, when, zipWithM, zipWithM_)
import Data.IORef (IORef, atomicModifyIORef', modifyIORef', newIORef, readIORef, writeIORef)
import Data.List (delete, (\\))
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Text qualified as Text
import Data.Tree (Tree, unfoldTree)
import Data.Word (Word8)
import Foreign.C.String (CString)
import Foreign.C.Types (CDouble(..), CInt(..))
import Foreign.Marshal.Array (newArray)
import Foreign.Ptr (FunPtr, Ptr, castFunPtr, nullFunPtr)
import Hatter.AppContext (AppContext)
import Hatter.Entry (haskellOnLazyBind, haskellRenderUI)
import Hatter.Marshal (peekBytes, peekText)
import Hatter.UIBridge (EventType, NodeType(..), NumProp(..), StrProp, unlimited)

type Platform = IORef Views

data Views = Views
  { vsNext      :: CInt
  , vsAll       :: Map CInt View
  , vsRoot      :: CInt
  , vsRows      :: Map CInt [CInt]
    -- ^ The rows of each list, including unused ones.
  , vsCounted   :: Map CInt Int
    -- ^ The number of items of each list that has to show them again.
  , vsAnimating :: Bool
  , vsClock     :: CDouble
    -- ^ The time of the last animation frame in milliseconds.
  , vsAsked     :: Bool
    -- ^ Whether the app asked for a render.
  , vsChanges   :: Int
    -- ^ The number of calls that change views.
  , vsMissed    :: Bool
    -- ^ Whether the app changed a view that was gone.
  , vsRestless  :: Bool
    -- ^ Whether another render of the same screen changed views.
  }

data View = View
  { viewType   :: NodeType
  , viewSet    :: Map String String
    -- ^ The properties and handlers that a new view doesn't have.
  , viewInside :: [CInt]
  }

-- | Register the platform in place of the stubs, for the whole process.
newPlatform :: IO Platform
newPlatform = do
  platform <- newIORef noViews
  let change f = modifyIORef' platform (\vs -> f vs { vsChanges = vsChanges vs + 1 })
      animating on = modifyIORef' platform (\vs -> vs { vsAnimating = on })
  callbacks <- sequence
    [ castFunPtr <$> wrapCreate (\kind -> change id >> atomicModifyIORef' platform (create (named kind)))
    , castFunPtr <$> wrapText (\node prop value ->
        peekText value >>= change . onView node . set (named prop :: StrProp) . Text.unpack)
    , castFunPtr <$> wrapNumber (\node prop (CDouble value) -> change (setNumber node (named prop) value))
    , castFunPtr <$> wrapImage (\node bytes len -> peekBytes bytes len >>= change . onView node . set ("image" :: String) . show)
    , castFunPtr <$> wrapHandler (\node event callback -> change (onView node (set (named event :: EventType) (show callback))))
    , castFunPtr <$> wrapHandler (\parent child index ->
        change (onView parent (inside ((\(before, after) -> before <> (child : after)) . splitAt (fromIntegral index)))))
    , castFunPtr <$> wrapChild (\parent child -> change (onView parent (inside (delete child))))
    , castFunPtr <$> wrapNode (change . destroy)
    , castFunPtr <$> wrapNode (\node -> change (\vs -> vs { vsRoot = node }))
    , castFunPtr <$> wrapAll (change (\vs -> vs { vsAll = Map.empty, vsRows = Map.empty, vsCounted = Map.empty }))
    ]
  -- All others in `UIBridgeCallbacks` are optional.
  c_registerViews =<< newArray (callbacks <> replicate 100 nullFunPtr)
  join (c_registerAnimation <$> wrapAsk (\_ -> animating True) <*> wrapAll (animating False))
  c_registerRedraw =<< wrapAsk (\_ -> modifyIORef' platform (\vs -> vs { vsAsked = True }))
  pure platform
  where
    -- The constructors are in the order of the numbers in `UIBridge.h`.
    named :: Enum a => CInt -> a
    named = toEnum . fromIntegral

noViews :: Views
noViews = Views
  { vsNext      = 1
  , vsAll       = Map.empty
  , vsRoot      = 0
  , vsRows      = Map.empty
  , vsCounted   = Map.empty
  , vsAnimating = False
  , vsClock     = 0
  , vsAsked     = False
  , vsChanges   = 0
  , vsMissed    = False
  , vsRestless  = False
  }

reset :: Platform -> IO ()
reset platform = writeIORef platform noViews

create :: NodeType -> Views -> (Views, CInt)
create kind vs = (vs { vsNext = node + 1, vsAll = Map.insert node (View kind Map.empty []) (vsAll vs) }, node)
  where node = vsNext vs

destroy :: CInt -> Views -> Views
destroy node vs = vs
  { vsAll     = inside (delete node) <$> Map.delete node (vsAll vs)
  , vsRows    = Map.delete node (vsRows vs)
  , vsCounted = Map.delete node (vsCounted vs)
  }

onView :: CInt -> (View -> View) -> Views -> Views
onView node f vs = vs { vsAll = Map.adjust f node (vsAll vs), vsMissed = vsMissed vs || Map.notMember node (vsAll vs) }

inside :: ([CInt] -> [CInt]) -> View -> View
inside f v = v { viewInside = f (viewInside v) }

set :: Show name => name -> String -> View -> View
set name value v = v { viewSet = (if new then Map.delete else (`Map.insert` value)) (show name) (viewSet v) }
  where new = value `elem` ["", "NaN", "0.0", show unlimited]

setNumber :: CInt -> NumProp -> Double -> Views -> Views
setNumber node prop value vs = case prop of
  PropPadding                -> setting [PropPadding, PropPaddingY]
  PropFontSize | isNaN value -> setting [PropFontSize, PropFontStyle]
  PropItemCount              -> (setting [prop]) { vsCounted = Map.insert node (round value) (vsCounted vs) }
  -- Some platforms can't take these off a view again.
  PropTouchPassthrough       -> onView node (set prop (if value == 0 then "off" else "on")) vs
  PropKeepAtEnd | value == 0 -> vs
  -- These do something once, and don't stay.
  PropAutoFocus              -> vs
  PropScrollToEnd            -> vs
  PropScrollToItem           -> vs
  _                          -> setting [prop]
  where
    setting props = onView node (\v -> foldr (\p -> set p (shown p v)) v props) vs
    shown p v
      -- NaN unsets these, so 0 is a value like any other.
      | value == 0, p `elem` [PropWidth .. PropMargin] = "0"
      -- New controls have a padding and an alignment.
      | value == 0, p `elem` [PropPadding, PropPaddingY, PropGravity], viewType v `elem` controls = "none"
      | otherwise = show value
    controls = [NodeButton, NodeTextInput, NodeSwitch, NodeBadge]

-- | Render the app, optionally scroll all lists, and run some animation frames.
-- There are two frames in a second. Lists ask for rows after each of these steps.
-- At the end, we render the same screen again.
display :: Platform -> Ptr AppContext -> Bool -> Int -> IO ()
display platform app scrolling frames = do
  rendering (haskellRenderUI app)
  when scrolling $ rendering (scroll platform app)
  replicateM_ frames $ rendering $ do
    vs <- readIORef platform
    when (vsAnimating vs) $ do
      writeIORef platform vs { vsClock = vsClock vs + 500 }
      c_onAnimationFrame app (vsClock vs + 500)
  before <- vsChanges <$> readIORef platform
  rendering (haskellRenderUI app)
  modifyIORef' platform (\vs -> vs { vsRestless = vsRestless vs || vsChanges vs /= before })
  where
    rendering render = do
      render
      showItems platform app
      asked <- atomicModifyIORef' platform (\vs -> (vs { vsAsked = False }, vsAsked vs))
      when asked $ rendering (haskellRenderUI app)

-- | Show other items in the rows of each list, and then the same ones again.
scroll :: Platform -> Ptr AppContext -> IO ()
scroll platform app = do
  vs <- readIORef platform
  forM_ [(list, viewInside view) | (list, view) <- Map.toList (vsAll vs), Map.member list (vsRows vs)] $ \(list, rows) ->
    forM_ [drop 1 rows <> take 1 rows, rows] $ \order -> zipWithM_ (haskellOnLazyBind app list) order [0 ..]

showItems :: Platform -> Ptr AppContext -> IO ()
showItems platform app = do
  counted <- vsCounted <$> readIORef platform
  forM_ (Map.toList counted) $ \(list, count) -> do
    rows <- Map.findWithDefault [] list . vsRows <$> readIORef platform
    -- Give each row another item than before.
    shown <- zipWithM (haskellOnLazyBind app list) (drop 1 rows <> take 1 rows <> repeat 0) (take count [0 ..])
    modifyIORef' platform $ \vs ->
      onView list (inside (const shown)) vs { vsRows = Map.insert list (shown <> (rows \\ shown)) (vsRows vs) }
  modifyIORef' platform $ \vs -> vs { vsCounted = Map.empty }

-- | Get the tree of views under the root. It says nothing about hidden views.
seen :: Views -> Tree (Maybe (NodeType, Map String String))
seen vs = unfoldTree (((fmap (viewType &&& viewSet)) &&& foldMap viewInside) . mfilter shown . (`Map.lookup` vsAll vs)) (vsRoot vs)
  where shown = Map.notMember (show PropHidden) . viewSet

type Wrap f = f -> IO (FunPtr f)
foreign import ccall "wrapper" wrapCreate  :: Wrap (CInt -> IO CInt)
foreign import ccall "wrapper" wrapText    :: Wrap (CInt -> CInt -> CString -> IO ())
foreign import ccall "wrapper" wrapNumber  :: Wrap (CInt -> CInt -> CDouble -> IO ())
foreign import ccall "wrapper" wrapImage   :: Wrap (CInt -> Ptr Word8 -> CInt -> IO ())
foreign import ccall "wrapper" wrapHandler :: Wrap (CInt -> CInt -> CInt -> IO ())
foreign import ccall "wrapper" wrapChild   :: Wrap (CInt -> CInt -> IO ())
foreign import ccall "wrapper" wrapNode    :: Wrap (CInt -> IO ())
foreign import ccall "wrapper" wrapAsk     :: Wrap (Ptr () -> IO ())
foreign import ccall "wrapper" wrapAll     :: Wrap (IO ())
foreign import ccall "ui_register_callbacks" c_registerViews :: Ptr (FunPtr ()) -> IO ()
foreign import ccall "animation_register_impl" c_registerAnimation :: FunPtr (Ptr () -> IO ()) -> FunPtr (IO ()) -> IO ()
foreign import ccall "redraw_register_impl" c_registerRedraw :: FunPtr (Ptr () -> IO ()) -> IO ()
foreign import ccall "haskellOnAnimationFrame" c_onAnimationFrame :: Ptr AppContext -> CDouble -> IO ()
