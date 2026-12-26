module Test.NumberTests (numberTests) where

import Control.Arrow (first)
import Data.Char (isDigit, isLetter, toLower)
import Data.List (nub, stripPrefix, (\\))
import Test.Tasty
import Test.Tasty.HUnit

import Hatter.Action (ListPosition)
import Hatter.SystemStyle (SystemStyle(..), baselineStyle)
import Hatter.UIBridge
import Hatter.Widget (Emphasis, InputType, ScaleType, SelfAlignment, TextAlignment)

numberTests :: TestTree
numberTests = testCase "our numbers are those of UIBridge.h" $ do
  header <- lines <$> readFile "include/UIBridge.h"
  let theirs = [ (map toLower (filter (/= '_') name), read number)
               | ["#define", 'U' : 'I' : '_' : name, number] <- map words header, all isDigit number ]
  (ours \\ theirs, theirs \\ ours) @?= ([], [])

-- | The numbers in Haskell. We use the names from C without underscores.
ours :: [(String, Int)]
ours = nub $ concat
  [ numbers [minBound :: NodeType ..]
  , numbers [minBound :: StrProp ..]
  , numbers [minBound :: NumProp ..]
  , numbers [minBound :: EventType ..]
  , numbers [minBound :: InputType ..]
  , numbers [minBound :: TextAlignment ..]
  -- `SelfStart` is `UI_ALIGN_START`.
  , first (("align" <>) . drop 4) <$> numbers [minBound :: SelfAlignment ..]
  , numbers [minBound :: ScaleType ..]
  , [ (name style, styleCode [style]) | style <- [minBound ..] ]
  , first ("emphasis" <>) <$> numbers [minBound :: Emphasis ..]
  , [("limitnone", round unlimited)]
  -- Haskell doesn't use this one.
  , [("picturemaxpixels", 2 ^ (26 :: Int))]
  , numbers [minBound :: ListPosition ..]
  , fields "sc" "color" (ssColors (baselineStyle False)) <> [("colorcount", colorCount)]
  , fields "sf" "font" (ssFonts (baselineStyle False)) <> [("fontcount", fontCount)]
  ]
  where
    name :: Show a => a -> String
    name = map toLower . show
    numbers :: (Enum a, Show a) => [a] -> [(String, Int)]
    numbers constructors = [ (name c, code c) | c <- constructors ]
    -- The order of the fields in a record is the order of the numbers.
    fields :: Show a => String -> String -> a -> [(String, Int)]
    fields prefix kind record =
      zip [ kind <> map toLower field | Just field <- stripPrefix prefix <$> words (map onlyLetters (show record)) ] [0 ..]
    onlyLetters c = if isLetter c then c else ' '
