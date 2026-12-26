module Main (main) where

import Demo (demo)
import Hatter.Terminal (runTerminal, terminalConfig)

main :: IO ()
main = runTerminal (terminalConfig "hatter-demo") demo
