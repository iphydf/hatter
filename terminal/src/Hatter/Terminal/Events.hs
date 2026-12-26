{-# LANGUAGE ImportQualifiedPost #-}
{-# LANGUAGE LambdaCase          #-}
{-# LANGUAGE OverloadedStrings   #-}
{-# LANGUAGE TupleSections       #-}
-- | State of the screen. Events from the user and requests from Hatter change it.
module Hatter.Terminal.Events
  ( St (..)
  , Event
  , begin
  , lifecycle
  , handle
  , answer
  ) where

import Control.Applicative ((<|>))
import Control.Exception (evaluate, try)
import Control.Monad (forM_, unless, when, (<=<))
import Control.Monad.IO.Class (MonadIO, liftIO)
import Control.Monad.State.Strict (StateT, execStateT, get, gets, modify, put)
import Data.Char (isSpace)
import Data.IORef (IORef, atomicModifyIORef', newIORef, writeIORef)
import Data.List (find, findIndex, intersperse, maximumBy, sortOn)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe, isJust, isNothing, listToMaybe)
import Data.Ord (comparing)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text
import Foreign.Ptr (Ptr)
import Graphics.Vty qualified as Vty
import Hatter (MobileApp)
import Hatter.Action (Action (..), ListPosition (..), OnChange (..), OnScroll (..))
import Hatter.AppContext (AppContext)
import Hatter.Entry
import Hatter.Lifecycle (LifecycleEvent (..), lifecycleToInt)
import Hatter.Marshal (withText, withoutControls)
import Hatter.Widget
import System.IO.Error (ioeGetErrorString)

import Hatter.Terminal.Draw
import Hatter.Terminal.Layout
import Hatter.Terminal.Platform

data St = St
  { stApp      :: !(Ptr AppContext)
  , stView     :: !(IORef (Maybe Widget))
    -- ^ The last rendered view. We clear this before the layout.
  , stGlyph    :: !(ResourceName -> Maybe Text)
  , stColours  :: !Colours
  , stSize     :: !(Two Int)
  , stWidget   :: !Widget
    -- ^ The view of the app.
  , stFrame    :: !Frame
  , stTitle    :: !Text
    -- ^ The top line of the screen, last logged.
  , stFocus    :: !(Maybe Focusable)
    -- ^ A field in this has the text to which the cursor belongs.
  , stCursor   :: !Int
  , stScroll   :: !(Map Path Scroll)
  , stScrolled :: !(Map Path (Jump, ListPosition, [Int]))
    -- ^ For lists that say where they are: the jump last seen, where
    -- they were, and their items' keys.
  , stPopups   :: ![Popup]
    -- ^ We only show the first popup. The others wait in this list.
  , stBehind   :: !(Maybe Focusable, Int)
    -- ^ The focus and the cursor of the app while there are popups.
  , stNotes    :: ![(Text, Text)]
    -- ^ Notifications, newest first.
  , stStatus   :: !(Maybe Text)
  , stEnded    :: !Bool
  }

-- | Something that we ask the user in a box over the app.
data Popup = Popup
  { popupTitle  :: Text
  , popupRows   :: Int -> [Widget]
    -- ^ Create the widgets for a number of columns.
  , popupTaps   :: [Event ()]
    -- ^ The actions of the buttons, see 'own'.
  , popupEsc    :: Event ()
  , popupTyping :: Text -> Event ()
    -- ^ The action for new text in the field.
  }

type Event = StateT St IO

-- | Start an app on a screen.
begin :: (ResourceName -> Maybe Text) -> Colours -> Two Int -> MobileApp -> IO St
begin glyph colours size mobileApp = do
  view <- newIORef Nothing
  -- The entry points handle exceptions in the view, so we evaluate it there.
  app <- newAppContextWith (\_ -> writeIORef view . Just <=< evaluated) mobileApp
  execStateT start St
    { stApp = app
    , stView = view
    , stGlyph = glyph
    , stColours = colours
    , stSize = size
    , stWidget = text ""
    , stFrame = Frame [] [] [] Nothing
    , stTitle = ""
    , stFocus = Nothing
    , stCursor = 0
    , stScroll = Map.empty
    , stScrolled = Map.empty
    , stPopups = []
    , stBehind = (Nothing, 0)
    , stNotes = []
    , stStatus = Nothing
    , stEnded = False
    }
  where
    start = do
      say ("started at " <> dimensions size)
      lifecycle [Create, Start, Resume]
      call haskellRenderUI

-- | Evaluate all of a value by comparing it with itself.
evaluated :: (Eq a, MonadIO m) => a -> m a
evaluated a = a <$ liftIO (evaluate (a == a))

lifecycle :: [LifecycleEvent] -> Event ()
lifecycle = mapM_ (\event -> call (`haskellOnLifecycle` lifecycleToInt event))

-- | Call an entry point of Hatter. If the app renders, we lay out the new view.
call :: (Ptr AppContext -> IO a) -> Event a
call entry = do
  st <- get
  result <- liftIO (entry (stApp st))
  view <- liftIO (atomicModifyIORef' (stView st) (Nothing,))
  forM_ view $ \widget -> modify (\s -> s { stWidget = widget }) >> relayout >> scrolled
  pure result

-- | So what happens can be followed in the log.
say :: Text -> Event ()
say = liftIO . logLine

-- | Short enough for a line in the log.
quoted :: Int -> Text -> Text
quoted most t = "\"" <> (if Text.length line > most then Text.take most line <> "\x2026" else line) <> "\""
  where line = drawable (Text.replace "\n" " " (withoutControls t))

dimensions :: Two Int -> Text
dimensions (Two w h) = Text.pack (show w <> "\x00d7" <> show h)

-- | The text drawn on something that can be tapped.
labelOf :: Frame -> Focusable -> Text
labelOf frame f = Text.unwords $ reverse
  [ Text.strip t | Write x y t _ <- takeWhile (not . below) (reverse (frameOps frame)), inside x y (focusVisible f), not (Text.null (Text.strip t)) ]
  where
    below (Fill rect _) = focusVisible f `within` rect
    below _             = False

-- | The text along the top of the screen.
topLine :: Frame -> Text
topLine frame = case [ (y, x, Text.strip t) | Write x y t _ <- frameOps frame, not (Text.null (Text.strip t)) ] of
  [] -> ""
  writes -> let top = minimum [ y | (y, _, _) <- writes ]
            in Text.unwords [ t | (_, _, t) <- sortOn (\(_, x, _) -> x) [ w | w@(y, _, _) <- writes, y == top ] ]

-- Drawing.

-- | Get the widget for the whole screen. It has the app, the status line and the
-- popup.
whole :: St -> Widget
whole st = stack $ column [styled (\s -> s { wsWeight = Just 1, wsAlignSelf = Just SelfStretch }) (stWidget st), below]
  -- This covers the app. The user can only reach the popup.
  : [ styled (\s -> s { wsBackgroundColor = Just (Color 0 0 0 0x80) }) (stack [box popup]) | popup <- take 1 (stPopups st) ]
  where
    colours = stColours st
    below = case (stNotes st, stStatus st) of
      ((_, note) : _, _) -> Tappable (own 0) (line ("\x25cf " <> note))
      ([], status)       -> line (fromMaybe "Tab: move \x00b7 Enter: tap \x00b7 Alt-Enter: hold \x00b7 Esc: back \x00b7 Ctrl-Q: quit" status)
    line = styled (\s -> s { wsBackgroundColor = Just (coloursText colours), wsMaxLines = Just 1 }) . coloredText (coloursBackground colours)
    room = min 72 (wide (stSize st) - 4)
    box popup = styled (\s -> s
      { wsBackgroundColor = Just (coloursBackground colours), wsBorderColor = Just (coloursText colours)
      , wsPadding = Just (widthOfColumns 2), wsPaddingY = Just 24, wsAlignSelf = Just SelfCenter, wsMaxWidth = Just (widthOfColumns (room + 4)) }) $
      column (concat [ [Text (TextConfig title (Just (fontOfSize 20)) Nothing), text ""] | title <- [popupTitle popup], not (Text.null title) ]
        <> popupRows popup room)

styled :: (WidgetStyle -> WidgetStyle) -> Widget -> Widget
styled change = Styled (change defaultStyle)

-- | Lays out the widgets again, as they are.
relayout :: Event ()
relayout = do
  st <- get
  let drawn = layout (Inputs defaultScale (stSize st) (`Map.lookup` stScroll st) (stGlyph st)) (whole st)
      reachable = frameFocus (drawn Nothing)
      -- The focus stays on what it was on, wherever that went.
      same f = maybe False (sameTarget (focusTarget f) . focusTarget) (stFocus st)
      kept = find (\f -> same f && Just (focusPath f) == fmap focusPath (stFocus st)) reachable <|> find same reachable
      focus = kept <|> listToMaybe ([ f | f <- reachable, Input _ config <- [focusTarget f], tiAutoFocus config ] <> reachable)
      -- The cursor goes to the end when the app changed the text itself.
      cursor = case focusTarget <$> focus of
        Just (Input _ new)
          | isJust kept, Just (Input _ old) <- focusTarget <$> stFocus st, tiValue old == tiValue new -> stCursor st
          | otherwise -> Text.length (tiValue new)
        _ -> 0
      frame = drawn ((, cursor) . focusPath <$> focus)
      title = topLine frame
  -- Evaluate this now. Otherwise, it would keep the last state in memory.
  _ <- evaluated (frame, focus, stNotes st, length (stPopups st))
  put st { stFocus = focus, stCursor = cursor, stFrame = frame, stTitle = title
           , stScroll = Map.fromList [ (viewPath v, held) | v <- frameViewports frame, Just held <- [viewHeld v] ] }
  when (title /= stTitle st) (say ("screen " <> quoted 60 title))
  -- A new focus is brought into view.
  when (isNothing kept && isJust focus) reveal

-- | The same thing to tap or type in, whatever is typed in it.
sameTarget :: Target -> Target -> Bool
sameTarget (Input a _) (Input b _) = a == b
sameTarget a b = a == b

-- | Tells lists that say so where they are, again near their start when
-- their items change there, and takes them to their end when their jump
-- changes.
scrolled :: Event ()
scrolled = do
  st <- get
  let views = [ (viewPath v, change, n, position v, viewItems v)
              | v <- frameViewports (stFrame st), Just (change, n) <- [viewScrolled v] ]
      position v
        | viewOffset v + viewShown v >= viewContent v = if nearStart v then ListBoth else ListEnd
        | nearStart v = ListStart
        | otherwise = ListMiddle
      nearStart v = viewOffset v <= viewShown v
      seen path = Map.lookup path (stScrolled st)
      moved = [ path | (path, _, n, _, _) <- views, Just (m, _, _) <- [seen path], m /= n, isNothing (jumpTo n) ]
      changed = [ (change, end)
                | (path, Just change, _, end, items) <- views
                , let (was, had) = known path items
                , was /= end || end `elem` [ListStart, ListBoth] && had /= items ]
      -- Like Android, don't report a new list that is at the end.
      known path items = maybe (ListEnd, items) (\(_, was, had) -> (was, had)) (seen path)
      -- Where they were and what they had, until they are where they move to.
      before path end items = if null moved then (end, items) else known path items
  kept <- evaluated (Map.fromList [ (path, (n, was, had)) | (path, _, n, end, items) <- views, let (was, had) = before path end items ])
  put st { stScrolled = kept, stScroll = foldr (`Map.insert` At maxBound) (stScroll st) moved }
  if not (null moved)
    then relayout >> scrolled
    else forM_ changed $ \(OnScroll change, now) ->
      call (\app -> haskellOnUIScroll app (fromIntegral change) (fromIntegral (fromEnum now)))

-- | Scroll the columns and rows around the focus until we see it.
reveal :: Event ()
reveal = do
  st <- get
  let hidden =
        [ (v, to)
        | (path, start, size) <- foldMap focusScrollers (stFocus st)
        , v <- frameViewports (stFrame st), viewPath v == path
        , let most = max 0 (viewContent v - viewShown v)
              to | start < viewOffset v || size >= viewShown v = min most start
                 | otherwise = min most (max (viewOffset v) (start + size - viewShown v))
        , to /= viewOffset v ]
  forM_ (take 1 hidden) $ \(v, to) -> scrollTo v to >> reveal

-- | Scroll a column or row and report the new position to the app.
scrollTo :: Viewport -> Int -> Event ()
scrollTo v offset = do
  modify (\st -> st { stScroll = Map.insert (viewPath v) (At offset) (stScroll st) })
  relayout
  scrolled

-- Events.

handle :: Vty.Event -> Event ()
handle = \case
  Vty.EvResize w h -> do
    say ("resize " <> dimensions (Two w h))
    modify (\st -> st { stSize = Two w h })
    liftIO (setScreenWidth (widthOfColumns w))
    call haskellRenderUI
  Vty.EvKey key mods -> screenKey key mods
  Vty.EvMouseDown x y pressed _ -> mouse x y pressed
  Vty.EvPaste bytes -> typing (Text.filter (/= '\r') (Text.decodeUtf8Lenient bytes))
  _ -> pure ()

answer :: Request -> Event ()
answer = \case
  Call entry -> call entry
  Quit -> quit
  ShowDialog title message buttons dismiss -> do
    say ("dialog " <> quoted 60 title <> " " <> quoted 60 message <> ": " <> Text.intercalate ", " (map fst buttons))
    choosing title buttons dismiss $ \given room -> [scrolling [text message], text "", inLine room given]
  ShowSheet title items dismiss -> do
    say ("sheet " <> quoted 60 title <> ": " <> Text.intercalate ", " (map fst items))
    choosing title items dismiss $ \given _ -> [scrolling [ Tappable action (text item') | (item', action) <- given ]]
  AskPath question suggested act done -> do
    say ("prompt " <> quoted 60 question)
    ask (prompt question act done "" (Text.pack suggested))
  Notify alert key line -> do
    when alert (say ("notify " <> quoted 60 line))
    -- An update does nothing if the user dismissed the notification.
    modify $ \st -> st { stNotes = if alert
      then (key, line) : filter ((/= key) . fst) (stNotes st)
      else [ (k, if k == key then line else l) | (k, l) <- stNotes st ] }
    relayout
  Unnotify key -> modify (\st -> st { stNotes = filter ((/= key) . fst) (stNotes st) }) >> relayout
  Status status -> do
    say ("status " <> quoted 60 status)
    modify (\st -> st { stStatus = if Text.null status then Nothing else Just status })
    relayout

-- Popups.

-- | Get the action of one of our own widgets. The numbers of the app start at 0, so
-- we use those below. The first one opens a notification, and the others are for the
-- buttons of the popup.
own :: Int -> Action
own n = Action (fromIntegral (-1 - n))

-- | Add a popup. The user sees it after closing the earlier ones.
ask :: Popup -> Event ()
ask popup = do
  modify $ \st -> st { stPopups = stPopups st <> [popup]
                     , stBehind = if null (stPopups st) then (stFocus st, stCursor st) else stBehind st }
  relayout

-- | Replace the popup with a new version of it.
replace :: Popup -> Event ()
replace popup = modify (\st -> st { stPopups = popup : drop 1 (stPopups st) }) >> relayout

-- | Close the popup and go back to the focus of the app.
close :: Event ()
close = do
  modify $ \st -> case drop 1 (stPopups st) of
    []   -> st { stPopups = [], stFocus = fst (stBehind st), stCursor = snd (stBehind st) }
    rest -> st { stPopups = rest, stFocus = Nothing }
  relayout

-- | Ask the user for one of several things.
choosing :: Text -> [(Text, IO ())] -> IO () -> ([(Text, Action)] -> Int -> [Widget]) -> Event ()
choosing title choices dismiss content = ask Popup
  { popupTitle = title
  , popupRows = content (zip (map fst choices) (map own [1 ..]))
  , popupTaps = [ close >> liftIO act | (_, act) <- choices ]
  , popupEsc = close >> liftIO dismiss
  , popupTyping = \_ -> pure ()
  }

-- | Ask for a path until the action works or the user gives up. If it fails, we show
-- the reason.
prompt :: Text -> (FilePath -> IO (Ptr AppContext -> IO ())) -> IO () -> Text -> Text -> Popup
prompt question act done reason typed = Popup
  { popupTitle = question
  , popupRows = \room -> styled (\s -> s { wsWidth = Just (widthOfColumns room) }) (TextInput (TextInputConfig InputText "" "" typed (OnChange (-1)) Nothing Nothing True))
      : [ text reason | not (Text.null reason) ] <> [text "", inLine room [("OK", own 1), ("Cancel", own 2)]]
  , popupTaps = [try', cancel]
  , popupEsc = cancel
  , popupTyping = replace . prompt question act done reason
  }
  where
    cancel = close >> liftIO done
    try' = liftIO (try (act (Text.unpack (Text.strip typed)))) >>= \case
      Right entry -> close >> call entry >> liftIO done
      Left e      -> replace (prompt question act done (Text.pack (ioeGetErrorString e)) typed)

-- | Let the user scroll the widgets if there isn't enough space for all.
scrolling :: [Widget] -> Widget
scrolling = styled (\s -> s { wsWeight = Just 1 }) . scrollColumn

-- | Put buttons in a row. If they don't fit, use a column.
inLine :: Int -> [(Text, Action)] -> Widget
inLine room given
  | sum [ textWidth label + 5 | (label, _) <- given ] - 1 <= room = row (intersperse (text " ") buttons)
  | otherwise = column buttons
  where buttons = map (uncurry button) given

-- | Editing keys for a line of text, or several, and the cursor in it.
edit :: Bool -> Vty.Key -> [Vty.Modifier] -> Text -> Int -> Maybe (Text, Int)
edit multiline key mods typed cursor = case (key, mods) of
  (Vty.KChar c, []) | c /= '\t' -> Just (insertAt cursor (Text.singleton c) typed)
  (Vty.KChar c, [Vty.MShift]) -> Just (insertAt cursor (Text.singleton c) typed)
  (Vty.KEnter, [Vty.MMeta]) | multiline -> Just (insertAt cursor "\n" typed)
  (Vty.KBS, _) | cursor > 0 -> Just (Text.take (cursor - 1) typed <> Text.drop cursor typed, cursor - 1)
  (Vty.KDel, _) -> Just (Text.take cursor typed <> Text.drop (cursor + 1) typed, cursor)
  (Vty.KChar 'd', [Vty.MCtrl]) -> Just (Text.take cursor typed <> Text.drop (cursor + 1) typed, cursor)
  (Vty.KLeft, []) -> Just (typed, max 0 (cursor - 1))
  (Vty.KRight, []) -> Just (typed, min (Text.length typed) (cursor + 1))
  (Vty.KHome, _) -> Just (typed, 0)
  (Vty.KChar 'a', [Vty.MCtrl]) -> Just (typed, 0)
  (Vty.KEnd, _) -> Just (typed, Text.length typed)
  (Vty.KChar 'e', [Vty.MCtrl]) -> Just (typed, Text.length typed)
  (Vty.KChar 'u', [Vty.MCtrl]) -> Just (Text.drop cursor typed, 0)
  (Vty.KChar 'k', [Vty.MCtrl]) -> Just (Text.take cursor typed, cursor)
  (Vty.KChar 'w', [Vty.MCtrl]) ->
    let before = Text.take cursor typed
        kept = Text.dropWhileEnd (not . isSpace) (Text.dropWhileEnd isSpace before)
    in Just (kept <> Text.drop cursor typed, Text.length kept)
  _ -> Nothing

-- | Insert text at the cursor. This also returns the new cursor.
insertAt :: Int -> Text -> Text -> (Text, Int)
insertAt cursor new old = (Text.take cursor old <> new <> Text.drop cursor old, cursor + Text.length new)

screenKey :: Vty.Key -> [Vty.Modifier] -> Event ()
screenKey key mods = do
  st <- get
  let here = stFocus st
  case (key, mods, focusTarget <$> here) of
    (Vty.KChar 'q', [Vty.MCtrl], _) -> quit
    (Vty.KChar 'c', [Vty.MCtrl], _) -> quit
    (Vty.KEsc, [], _) | popup : _ <- stPopups st -> say "dismissed" >> popupEsc popup
    (Vty.KEsc, [], _) -> call haskellOnBack >>= \handled ->
      say (if handled == 0 then "back, but there's nowhere to go" else "back")
    (Vty.KChar '\t', [], _) -> step 1
    (Vty.KBackTab, _, _) -> step (-1)
    (Vty.KDown, [], _) -> step 1
    (Vty.KUp, [], _) -> step (-1)
    (Vty.KPageDown, [], _) -> page 1
    (Vty.KPageUp, [], _) -> page (-1)
    (Vty.KEnter, [], Just (Input _ _)) -> submit
    (Vty.KEnter, [], Just (Tap _ _)) -> mapM_ tap here
    (Vty.KChar ' ', [], Just (Tap _ _)) -> mapM_ tap here
    (Vty.KEnter, [Vty.MMeta], Just (Tap _ (Just hold))) -> mapM_ (\f -> press "hold" f hold) here
    (_, _, Just (Input _ config))
      | Just edited <- edit (tiInputType config == InputMultiline) key mods (tiValue config) (stCursor st) -> mapM_ (typedInto edited) here
    (Vty.KLeft, [], _) -> step (-1)
    (Vty.KRight, [], _) -> step 1
    (Vty.KChar c, m, _) | null m || m == [Vty.MShift], c /= '\t' -> typing (Text.singleton c)
    _ -> pure ()

-- | Types into the focused input, or else the first there is, at its end.
typing :: Text -> Event ()
typing new = do
  st <- get
  let cursor i config = if Just (focusPath i) == fmap focusPath (stFocus st) then stCursor st else Text.length (tiValue config)
      line config = if tiInputType config == InputMultiline then new else Text.replace "\n" " " new
  sequence_ $ take 1
    [ typedInto (insertAt (cursor i config) (line config) (tiValue config)) i
    | i <- maybe id (:) (stFocus st) (frameFocus (stFrame st)), Input _ config <- [focusTarget i] ]

-- | Set the text of an input and move the cursor.
typedInto :: (Text, Int) -> Focusable -> Event ()
typedInto (typed, cursor) i = case focusTarget i of
  Input (OnChange n) config -> do
    modify (\st -> st { stFocus = Just i { focusTarget = Input (OnChange n) config { tiValue = typed } }, stCursor = cursor })
    if typed == tiValue config then relayout
      else if n < 0 then gets stPopups >>= mapM_ (`popupTyping` typed) . take 1
      else call (\app -> withText typed (haskellOnUITextChange app (fromIntegral n)))
  _ -> pure ()

-- | Taps it, or holds it if it can only be held.
tap :: Focusable -> Event ()
tap f = case focusTarget f of
  Tap (Just action) _ -> press "tap" f action
  Tap Nothing (Just hold) -> press "hold" f hold
  _ -> pure ()

press :: Text -> Focusable -> Action -> Event ()
press verb f action = do
  frame <- gets stFrame
  say (verb <> " " <> quoted 40 (labelOf frame f))
  fire action

fire :: Action -> Event ()
fire (Action n)
  | n >= 0    = call (`haskellOnUIEvent` fromIntegral n)
  | otherwise = gets stPopups >>= \popups ->
      sequence_ (take 1 (drop (fromIntegral (-1 - n)) (openNotification : concatMap popupTaps (take 1 popups))))

openNotification :: Event ()
openNotification = gets stNotes >>= mapM_ open . take 1
  where
    open (key, _) = do
      modify (\st -> st { stNotes = drop 1 (stNotes st) })
      call (\app -> withText key (haskellOnNotificationOpened app))
      relayout

-- | Enter in an input taps what comes after it, like a form's button.
submit :: Event ()
submit = do
  st <- get
  let after = drop 1 (dropWhile ((/= fmap focusPath (stFocus st)) . Just . focusPath) (frameFocus (stFrame st)))
  -- The notification isn't a button of the app.
  sequence_ (take 1 [ press "tap" f a | f <- after, Tap (Just a) _ <- [focusTarget f], a /= own 0 ])

step :: Int -> Event ()
step n = do
  st <- get
  let list = frameFocus (stFrame st)
  unless (null list) $ do
    let here = fromMaybe (if n > 0 then -1 else 0) (findIndex ((== fmap focusPath (stFocus st)) . Just . focusPath) list)
    modify (\s -> s { stFocus = Just (list !! ((here + n) `mod` length list)) })
    relayout
    reveal

-- | Scrolls the list the focus is in, or the biggest, a page.
page :: Int -> Event ()
page n = do
  st <- get
  let views = [ v | v <- frameViewports (stFrame st), not (isEmpty (viewVisible v)) ]
      focusedView = listToMaybe [ v | (path, _, _) <- foldMap focusScrollers (stFocus st), v <- views, viewPath v == path ]
      biggest = if null views then Nothing else Just (maximumBy (comparing (product . rectSize . viewVisible)) views)
  forM_ (focusedView <|> biggest) $ \v -> scrollTo v (viewOffset v + n * max 1 (viewShown v - 1))

mouse :: Int -> Int -> Vty.Button -> Event ()
mouse x y pressed = do
  st <- get
  let hit = listToMaybe (reverse [ f | f <- frameFocus (stFrame st), inside x y (focusVisible f) ])
      under = listToMaybe (reverse [ v | v <- frameViewports (stFrame st), inside x y (viewVisible v) ])
  case pressed of
    Vty.BLeft
      | Just f <- hit -> do
          modify (\s -> s { stFocus = Just f })
          case focusTarget f of
            Tap _ _ -> tap f
            Input _ config -> do
              modify (\s -> s { stCursor = Text.length (tiValue config) })
              relayout
    Vty.BRight | Just f <- hit, Tap _ (Just hold) <- focusTarget f -> do
      modify (\s -> s { stFocus = Just f })
      press "hold" f hold
    Vty.BScrollDown | Just v <- under -> scrollTo v (viewOffset v + 3)
    Vty.BScrollUp | Just v <- under -> scrollTo v (viewOffset v - 3)
    _ -> pure ()

quit :: Event ()
quit = say "quit" >> modify (\st -> st { stEnded = True })
