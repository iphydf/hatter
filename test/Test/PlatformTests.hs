-- | Platform service tests: Permission, SecureStorage, BLE, Dialog,
-- AuthSession, PlatformSignIn, Location, BottomSheet, Camera, HTTP,
-- NetworkStatus.
module Test.PlatformTests
  ( requestsTests
  , permissionTests
  , secureStorageTests
  , bleTests
  , dialogTests
  , authSessionTests
  , platformSignInTests
  , locationTests
  , notificationTests
  , bottomSheetTests
  , cameraTests
  , httpTests
  , networkStatusTests
  , absentTests
  ) where

import Test.Tasty
import Test.Tasty.HUnit

import Data.ByteString qualified as BS
import Data.IORef (newIORef, readIORef, writeIORef, modifyIORef')
import Data.IntMap.Strict qualified as IntMap
import Data.UUID.Types qualified as UUID
import Data.List (isInfixOf)
import Data.List.NonEmpty (NonEmpty(..))
import Data.Text qualified as Text
import Data.Word (Word32)
import Foreign.C.String (newCString)
import Foreign.Marshal.Alloc (free)
import Foreign.Ptr (castPtr, nullPtr)
import Hatter.Entry (haskellRenderUI, newAppContext)
import Hatter.Animation (AnimationState(..))
import Hatter.AppContext (AppContext(..), freeAppContext, derefAppContext)
import Hatter.Widget (TextConfig(..), Widget(..), WidgetStyle(..), column, defaultStyle, linearAnimation, text)
import Hatter.Permission
  ( PermissionStatus(..)
  , PermissionState
  , requestPermission
  , checkPermission
  , dispatchPermissionResult
  , permissionToInt
  , permissionStatusFromInt
  , Permission(..)
  )
import Hatter.SecureStorage
  ( SecureStorageStatus(..)
  , SecureStorageState
  , secureStorageWrite
  , secureStorageRead
  , secureStorageDelete
  , storageStatusFromInt
  )
import Hatter.Ble
  ( BleAdapterStatus(..)
  , BleScanResult(..)
  , BleDeviceAddress(..)
  , BleServiceUuid(..)
  , BleCharacteristicUuid(..)
  , BleCharacteristicValue(..)
  , BleMtu(..)
  , BleConnectionEvent(..)
  , BleCharacteristicProperty(..)
  , BleDiscoveredCharacteristic(..)
  , BleWriteMode(..)
  , BleGattOperation(..)
  , BleGattError(..)
  , BleGattCompletion(..)
  , BleState(..)
  , BleAdvertisement(..)
  , ManufacturerId(..)
  , AdvertisementParseError(..)
  , AdvertisementParseErrors(..)
  , BleAdvertisementWithErrors(..)
  , AdStructureOffset(..)
  , AdStructureTruncation(..)
  , ServiceDataTruncation(..)
  , ManufacturerDataTruncation(..)
  , emptyBleAdvertisement
  , parseBleAdvertisement
  , serviceDataForUuid
  , newBleState
  , bleAdapterStatusFromInt
  , bleAdapterStatusToInt
  , bleConnectionEventFromInt
  , bleConnectionEventToInt
  , bleGattOperationFromInt
  , bleGattOperationToInt
  , bleCharacteristicPropertiesFromBits
  , bleCharacteristicPropertiesToBits
  , checkBleAdapter
  , startBleScan
  , BleScanFilter(..)
  , startFilteredBleScan
  , stopBleScan
  , connectBleDevice
  , disconnectBleDevice
  , discoverBleServices
  , readBleCharacteristic
  , writeBleCharacteristic
  , subscribeBleCharacteristic
  , unsubscribeBleCharacteristic
  , requestBleMtu
  , dispatchBleScanResult
  , dispatchBleConnectionEvent
  , dispatchBleCharacteristicDiscovered
  , dispatchBleGattCompletion
  , dispatchBleNotification
  )
import Hatter.Dialog
  ( DialogAction(..)
  , DialogConfig(..)
  , DialogState
  , showDialog
  , dispatchDialogResult
  , dialogActionFromInt
  )
import Hatter.AuthSession
  ( AuthSessionResult(..)
  , AuthSessionState
  , startAuthSession
  , dispatchAuthSessionResult
  , authSessionResultFromInt
  )
import Hatter.PlatformSignIn
  ( SignInProvider(..)
  , SignInCredential(..)
  , SignInResult(..)
  , PlatformSignInState
  , startPlatformSignIn
  , dispatchPlatformSignInResult
  , signInResultFromInt
  , providerToInt
  , providerFromInt
  )
import Hatter.Location
  ( LocationData(..)
  , LocationState(..)
  , newLocationState
  , startLocationUpdates
  , stopLocationUpdates
  , dispatchLocationUpdate
  )
import Hatter.Notification
  ( Notification(..)
  , NotificationKind(..)
  , cancelNotification
  , fullScreenAllowed
  , notificationsAllowed
  , showNotification
  , updateNotification
  )
import Hatter.BottomSheet
  ( BottomSheetAction(..)
  , BottomSheetConfig(..)
  , BottomSheetState
  , showBottomSheet
  , dispatchBottomSheetResult
  , bottomSheetActionFromInt
  )
import Hatter.Camera
  ( CameraStatus(..)
  , Picture(..)
  , CameraResult(..)
  , CameraEvent(..)
  , cameraSourceToInt
  , cameraStatusFromInt
  , capturePhoto
  , startVideoCapture
  , stopCameraSession
  , dispatchCameraResult
  , dispatchVideoFrame
  , dispatchAudioChunk
  , CameraSource(..)
  )
import Hatter.Http
  ( HttpMethod(..)
  , HttpRequest(..)
  , HttpResponse(..)
  , HttpError(..)
  , HttpState
  , httpMethodToInt
  , performRequest
  , serializeHeaders
  , parseHeaders
  , dispatchHttpResult
  )
import Hatter.NetworkStatus
  ( NetworkTransport(..)
  , NetworkStatus(..)
  , NetworkStatusState(..)
  , newNetworkStatusState
  , startNetworkMonitoring
  , stopNetworkMonitoring
  , dispatchNetworkStatusChange
  , networkTransportFromInt
  , networkTransportToInt
  )
import Hatter.Requests (Requests, answer, newRequests, request)
import Hatter.Types (UserState(..))
import Test.Helpers (captureStderr, makeSimpleApp, testApp, withAppContext)

-- | Send a request, answer it, and get everything that the callback received. The
-- number of the request is 0.
heardFrom :: (Requests result -> IO ()) -> IO [result]
heardFrom answers = do
  heard <- newIORef []
  requests <- newRequests =<< newIORef nullPtr
  request requests (\result -> modifyIORef' heard (result :)) (\_ _ -> pure ())
  answers requests
  reverse <$> readIORef heard

requestsTests :: TestTree
requestsTests = testGroup "Requests"
  [ testCase "a request is answered once, by its number" $ do
      requests <- newRequests =<< newIORef nullPtr
      heard <- newIORef []
      let ask name = request requests (\result -> modifyIORef' heard ((name, result) :)) (\_ number -> pure number)
      first <- ask 'a'
      second <- ask 'b'
      (first, second) @?= (0, 1)
      answer "test" requests second 0 (Just "ok")
      answer "test" requests second 0 (Just "again")
      answer "test" requests 9 0 (Just "never asked")
      answer "test" requests first 7 Nothing
      answer "test" requests first 0 (Just ("after an unknown code" :: String))
      readIORef heard >>= (@?= [('a', "after an unknown code"), ('b', "ok")])
  ]

-- | Permission tests.  The @ffiPermState@ parameter is the 'PermissionState'
-- from a context created once in 'main' via 'startMobileApp'.  This
-- ensures the C desktop stub's @g_permission_ctx@ points to a valid context
-- for the FFI round-trip tests, without racing with other tests.
-- | Uses 'sequentialTestGroup' because these tests share a
-- 'PermissionState' with a mutable request ID counter.
permissionTests :: PermissionState -> TestTree
permissionTests ffiPermState = sequentialTestGroup "Permission" AllFinish
  [ testCase "requestPermission fires callback with PermissionGranted on desktop" $ do
      ref <- newIORef (Nothing :: Maybe PermissionStatus)
      requestPermission ffiPermState PermissionCamera
        (\status -> modifyIORef' ref (const (Just status)))
      result <- readIORef ref
      result @?= Just PermissionGranted

  , testCase "checkPermission returns PermissionGranted on desktop" $ do
      status <- checkPermission PermissionLocation
      status @?= PermissionGranted

  , testCase "dispatchPermissionResult with PermissionDenied fires callback correctly" $
      heardFrom (\requests -> dispatchPermissionResult requests 0 1) >>= (@?= [PermissionDenied])

  , testCase "multiple simultaneous pending requests dispatch independently" $ do
      refA <- newIORef (Nothing :: Maybe PermissionStatus)
      refB <- newIORef (Nothing :: Maybe PermissionStatus)
      requestPermission ffiPermState PermissionCamera
        (\status -> modifyIORef' refA (const (Just status)))
      requestPermission ffiPermState PermissionContacts
        (\status -> modifyIORef' refB (const (Just status)))
      resultA <- readIORef refA
      resultB <- readIORef refB
      resultA @?= Just PermissionGranted
      resultB @?= Just PermissionGranted

  , testCase "permissionToInt covers all constructors" $ do
      permissionToInt PermissionLocation   @?= 0
      permissionToInt PermissionBluetooth  @?= 1
      permissionToInt PermissionCamera     @?= 2
      permissionToInt PermissionMicrophone @?= 3
      permissionToInt PermissionContacts   @?= 4
      permissionToInt PermissionStorage    @?= 5

  , testCase "permissionStatusFromInt roundtrips valid codes" $ do
      permissionStatusFromInt 0 @?= Just PermissionGranted
      permissionStatusFromInt 1 @?= Just PermissionDenied

  , testCase "permissionStatusFromInt returns Nothing for unknown codes" $ do
      permissionStatusFromInt 2 @?= Nothing
      permissionStatusFromInt (-1) @?= Nothing
      permissionStatusFromInt 100 @?= Nothing
  ]

-- | Secure storage tests.  The @ffiSecureStorageState@ parameter is the
-- 'SecureStorageState' from a context created once in 'main' via
-- 'haskellCreateContext', ensuring the C desktop stub dispatches through
-- a valid context pointer.
-- Uses 'sequentialTestGroup' because these tests share mutable state
-- (the C global key-value store and the Haskell callback registry).
secureStorageTests :: SecureStorageState -> TestTree
secureStorageTests ffiSecureStorageState = sequentialTestGroup "SecureStorage" AllFinish
  [ testCase "write then read returns written value" $ do
      statusRef <- newIORef (Nothing :: Maybe SecureStorageStatus)
      valueRef  <- newIORef (Nothing :: Maybe Text.Text)
      secureStorageWrite ffiSecureStorageState "test_key" "test_value"
        (\status -> modifyIORef' statusRef (const (Just status)))
      writeStatus <- readIORef statusRef
      writeStatus @?= Just StorageSuccess
      secureStorageRead ffiSecureStorageState "test_key"
        (\status maybeVal -> do
          modifyIORef' statusRef (const (Just status))
          modifyIORef' valueRef  (const maybeVal))
      readStatus <- readIORef statusRef
      readValue  <- readIORef valueRef
      readStatus @?= Just StorageSuccess
      readValue  @?= Just "test_value"

  , testCase "read nonexistent key returns StorageNotFound" $ do
      statusRef <- newIORef (Nothing :: Maybe SecureStorageStatus)
      valueRef  <- newIORef (Nothing :: Maybe Text.Text)
      secureStorageRead ffiSecureStorageState "nonexistent_key_12345"
        (\status maybeVal -> do
          modifyIORef' statusRef (const (Just status))
          modifyIORef' valueRef  (const maybeVal))
      readStatus <- readIORef statusRef
      readValue  <- readIORef valueRef
      readStatus @?= Just StorageNotFound
      readValue  @?= Nothing

  , testCase "delete then read returns StorageNotFound" $ do
      statusRef <- newIORef (Nothing :: Maybe SecureStorageStatus)
      valueRef  <- newIORef (Nothing :: Maybe Text.Text)
      secureStorageWrite ffiSecureStorageState "delete_me" "some_value"
        (\_ -> pure ())
      secureStorageDelete ffiSecureStorageState "delete_me"
        (\status -> modifyIORef' statusRef (const (Just status)))
      deleteStatus <- readIORef statusRef
      deleteStatus @?= Just StorageSuccess
      secureStorageRead ffiSecureStorageState "delete_me"
        (\status maybeVal -> do
          modifyIORef' statusRef (const (Just status))
          modifyIORef' valueRef  (const maybeVal))
      readStatus <- readIORef statusRef
      readValue  <- readIORef valueRef
      readStatus @?= Just StorageNotFound
      readValue  @?= Nothing

  , testCase "write overwrites existing value" $ do
      valueRef <- newIORef (Nothing :: Maybe Text.Text)
      secureStorageWrite ffiSecureStorageState "overwrite_key" "first"
        (\_ -> pure ())
      secureStorageWrite ffiSecureStorageState "overwrite_key" "second"
        (\_ -> pure ())
      secureStorageRead ffiSecureStorageState "overwrite_key"
        (\_ maybeVal -> modifyIORef' valueRef (const maybeVal))
      readValue <- readIORef valueRef
      readValue @?= Just "second"

  , testCase "storageStatusFromInt roundtrips valid codes" $ do
      storageStatusFromInt 0 @?= Just StorageSuccess
      storageStatusFromInt 1 @?= Just StorageNotFound
      storageStatusFromInt 2 @?= Just StorageError

  , testCase "storageStatusFromInt rejects unknown codes" $ do
      storageStatusFromInt 3 @?= Nothing
      storageStatusFromInt (-1) @?= Nothing
      storageStatusFromInt 100 @?= Nothing
  ]

-- | BLE scanning and connection tests.  The 'BleState' argument is
-- wired to a real FFI app context, so the connect test exercises the
-- actual desktop C stub round trip (Haskell -> ble_connect ->
-- haskellOnBleConnectionEvent -> callback).
-- | KKM's 0x2080 ext-data service UUID, built with the total
-- fromWords.
kkmExtDataUuid :: UUID.UUID
kkmExtDataUuid = UUID.fromWords 0x00002080 0x00001000 0x80000080 0x5F9B34FB

bleTests :: BleState -> TestTree
bleTests ffiBleState = testGroup "BLE"
  [ testCase "bleAdapterStatusFromInt roundtrips all constructors" $ do
      let allStatuses = [BleAdapterOff, BleAdapterOn, BleAdapterUnauthorized, BleAdapterUnsupported]
      mapM_ (\status ->
        bleAdapterStatusFromInt (bleAdapterStatusToInt status) @?= Just status
        ) allStatuses

  , testCase "bleAdapterStatusFromInt returns Nothing for unknown codes" $ do
      bleAdapterStatusFromInt 4 @?= Nothing
      bleAdapterStatusFromInt (-1) @?= Nothing
      bleAdapterStatusFromInt 100 @?= Nothing

  , testCase "bleAdapterStatusToInt produces expected codes" $ do
      bleAdapterStatusToInt BleAdapterOff          @?= 0
      bleAdapterStatusToInt BleAdapterOn           @?= 1
      bleAdapterStatusToInt BleAdapterUnauthorized @?= 2
      bleAdapterStatusToInt BleAdapterUnsupported  @?= 3

  , testCase "checkBleAdapter returns BleAdapterOn on desktop" $ do
      status <- checkBleAdapter
      status @?= BleAdapterOn

  , testCase "startBleScan registers callback" $ do
      bleState <- newBleState =<< newIORef nullPtr
      startBleScan bleState (\_ -> pure ())
      maybeCb <- readIORef (blesScanCallback bleState)
      case maybeCb of
        Nothing -> assertFailure "callback should be Just after startBleScan"
        Just _  -> pure ()

  , testCase "stopBleScan clears callback" $ do
      bleState <- newBleState =<< newIORef nullPtr
      startBleScan bleState (\_ -> pure ())
      stopBleScan bleState
      maybeCb <- readIORef (blesScanCallback bleState)
      case maybeCb of
        Nothing -> pure ()
        Just _  -> assertFailure "callback should be Nothing after stopBleScan"

  , testCase "dispatchBleScanResult fires registered callback" $ do
      bleState <- newBleState =<< newIORef nullPtr
      ref <- newIORef (Nothing :: Maybe BleScanResult)
      startBleScan bleState (\result -> writeIORef ref (Just result))
      cName <- newCString "TestDevice"
      cAddr <- newCString "AA:BB:CC:DD:EE:FF"
      dispatchBleScanResult bleState cName cAddr (-42) nullPtr 0
      free cName
      free cAddr
      result <- readIORef ref
      case result of
        Nothing -> assertFailure "callback should have been fired"
        Just scanResult -> do
          bsrDeviceName scanResult @?= "TestDevice"
          bsrDeviceAddress scanResult @?= BleDeviceAddress "AA:BB:CC:DD:EE:FF"
          bsrRssi scanResult @?= (-42)
          bsrAdvertisement scanResult @?= Right emptyBleAdvertisement

  , testCase "dispatchBleScanResult with no active scan is no-op" $ do
      bleState <- newBleState =<< newIORef nullPtr
      cName <- newCString "Ignored"
      cAddr <- newCString "00:00:00:00:00:00"
      -- Should not throw or crash
      dispatchBleScanResult bleState cName cAddr 0 nullPtr 0
      free cName
      free cAddr

  , testCase "multiple scan results accumulate" $ do
      bleState <- newBleState =<< newIORef nullPtr
      ref <- newIORef ([] :: [BleScanResult])
      startBleScan bleState (\result -> modifyIORef' ref (++ [result]))
      cName1 <- newCString "Device1"
      cAddr1 <- newCString "11:22:33:44:55:66"
      dispatchBleScanResult bleState cName1 cAddr1 (-50) nullPtr 0
      free cName1
      free cAddr1
      cName2 <- newCString "Device2"
      cAddr2 <- newCString "AA:BB:CC:DD:EE:FF"
      dispatchBleScanResult bleState cName2 cAddr2 (-70) nullPtr 0
      free cName2
      free cAddr2
      results <- readIORef ref
      length results @?= 2
      case results of
        [first, second] -> do
          bsrDeviceName first @?= "Device1"
          bsrDeviceName second @?= "Device2"
        _ -> assertFailure "expected exactly 2 results"

  , testCase "startBleScan replaces existing callback" $ do
      bleState <- newBleState =<< newIORef nullPtr
      refOld <- newIORef (0 :: Int)
      refNew <- newIORef (0 :: Int)
      startBleScan bleState (\_ -> modifyIORef' refOld (+ 1))
      -- Replace with new callback
      startBleScan bleState (\_ -> modifyIORef' refNew (+ 1))
      cName <- newCString "Test"
      cAddr <- newCString "00:11:22:33:44:55"
      dispatchBleScanResult bleState cName cAddr (-60) nullPtr 0
      free cName
      free cAddr
      oldCount <- readIORef refOld
      newCount <- readIORef refNew
      oldCount @?= 0
      newCount @?= 1

  , testCase "null device name handled as empty Text" $ do
      bleState <- newBleState =<< newIORef nullPtr
      ref <- newIORef (Nothing :: Maybe BleScanResult)
      startBleScan bleState (\result -> writeIORef ref (Just result))
      cAddr <- newCString "FF:EE:DD:CC:BB:AA"
      dispatchBleScanResult bleState nullPtr cAddr (-80) nullPtr 0
      free cAddr
      result <- readIORef ref
      case result of
        Nothing -> assertFailure "callback should have been fired"
        Just scanResult -> do
          bsrDeviceName scanResult @?= ""
          bsrDeviceAddress scanResult @?= BleDeviceAddress "FF:EE:DD:CC:BB:AA"

  , testCase "dispatchBleScanResult parses the advertisement bytes" $ do
      bleState <- newBleState =<< newIORef nullPtr
      ref <- newIORef (Nothing :: Maybe BleScanResult)
      startBleScan bleState (\result -> writeIORef ref (Just result))
      cName <- newCString "KBPro-F4F5F6"
      cAddr <- newCString "BC:57:29:F4:F5:F6"
      -- flags, then 0x2080 service data carrying 55 00 01 F6.
      let advBytes = BS.pack
            [ 0x02, 0x01, 0x06
            , 0x07, 0x16, 0x80, 0x20, 0x55, 0x00, 0x01, 0xF6
            ]
      BS.length advBytes @?= 11
      BS.useAsCStringLen advBytes (\(advPtr, _len) ->
        dispatchBleScanResult bleState cName cAddr (-42) (castPtr advPtr) 11)
      free cName
      free cAddr
      result <- readIORef ref
      case result of
        Nothing -> assertFailure "callback should have been fired"
        Just scanResult ->
          fmap (serviceDataForUuid kkmExtDataUuid)
              (bsrAdvertisement scanResult)
            @?= Right (Just (BS.pack [0x55, 0x00, 0x01, 0xF6]))

  , testCase "parseBleAdvertisement reads 16-bit service data" $
      parseBleAdvertisement
          (BS.pack [0x02, 0x01, 0x06, 0x05, 0x16, 0xED, 0xFE, 0x2A, 0x63])
        @?= Right BleAdvertisement
          { advServiceData =
              [(UUID.fromWords 0x0000FEED 0x00001000 0x80000080 0x5F9B34FB, BS.pack [0x2A, 0x63])]
          , advManufacturerData = []
          }

  , testCase "parseBleAdvertisement reads 128-bit service data" $
      -- UUID travels little-endian on air; this is
      -- 50DB505C-8AC4-4738-8448-3B1D9CC09CC5 reversed, then one byte.
      parseBleAdvertisement
          (BS.pack
            [ 0x12, 0x21
            , 0xC5, 0x9C, 0xC0, 0x9C, 0x1D, 0x3B, 0x48, 0x84
            , 0x38, 0x47, 0xC4, 0x8A, 0x5C, 0x50, 0xDB, 0x50
            , 0x7F
            ])
        @?= Right BleAdvertisement
          { advServiceData =
              [(UUID.fromWords 0x50DB505C 0x8AC44738 0x84483B1D 0x9CC09CC5, BS.pack [0x7F])]
          , advManufacturerData = []
          }

  , testCase "parseBleAdvertisement reads manufacturer data" $
      -- KKM's company id 0x0A53, little-endian on air.
      parseBleAdvertisement (BS.pack [0x04, 0xFF, 0x53, 0x0A, 0x21])
        @?= Right BleAdvertisement
          { advServiceData = []
          , advManufacturerData = [(ManufacturerId 0x0A53, BS.pack [0x21])]
          }

  , testCase "parseBleAdvertisement keeps entry order across types" $
      parseBleAdvertisement
          (BS.pack
            [ 0x04, 0x16, 0xAA, 0xFE, 0x01
            , 0x03, 0xFF, 0x4C, 0x00
            , 0x04, 0x16, 0x80, 0x20, 0x02
            ])
        @?= Right BleAdvertisement
          { advServiceData =
              [ (UUID.fromWords 0x0000FEAA 0x00001000 0x80000080 0x5F9B34FB, BS.pack [0x01])
              , (UUID.fromWords 0x00002080 0x00001000 0x80000080 0x5F9B34FB, BS.pack [0x02])
              ]
          , advManufacturerData = [(ManufacturerId 0x004C, BS.empty)]
          }

  , testCase "parseBleAdvertisement stops at the zero padding" $
      -- ScanRecord.getBytes() zero-pads to the advertisement buffer
      -- size; the padding must not become phantom entries.
      parseBleAdvertisement
          (BS.pack [0x05, 0x16, 0xED, 0xFE, 0x2A, 0x63, 0x00, 0x00, 0x00, 0x00])
        @?= Right BleAdvertisement
          { advServiceData =
              [(UUID.fromWords 0x0000FEED 0x00001000 0x80000080 0x5F9B34FB, BS.pack [0x2A, 0x63])]
          , advManufacturerData = []
          }

  , testCase "a truncated structure reports its offset and keeps the salvage" $
      -- The second structure (length byte at offset 5) claims 9
      -- bytes but only 3 follow; the well-formed manufacturer data
      -- before it survives in the partial advertisement.
      parseBleAdvertisement
          (BS.pack [0x04, 0xFF, 0x53, 0x0A, 0x21, 0x09, 0x16, 0xED, 0xFE])
        @?= Left BleAdvertisementWithErrors
          { partialAdvertisement = BleAdvertisement
              { advServiceData = []
              , advManufacturerData = [(ManufacturerId 0x0A53, BS.pack [0x21])]
              }
          , advertisementParseErrors = AdvertisementParseErrors
              (AdStructureTruncated (AdStructureTruncation (AdStructureOffset 5) 9 3) :| [])
          }

  , testCase "a mid-stream defect keeps the structures around it" $
      -- Defective service data first, valid manufacturer data after:
      -- the defect skips only its own structure.
      parseBleAdvertisement
          (BS.pack [0x02, 0x16, 0xED, 0x04, 0xFF, 0x53, 0x0A, 0x21])
        @?= Left BleAdvertisementWithErrors
          { partialAdvertisement = BleAdvertisement
              { advServiceData = []
              , advManufacturerData = [(ManufacturerId 0x0A53, BS.pack [0x21])]
              }
          , advertisementParseErrors = AdvertisementParseErrors
              (ServiceDataUuidTruncated
                 (ServiceDataTruncation (AdStructureOffset 0) 0x16 2 1) :| [])
          }

  , testCase "a truncated 128-bit service data UUID never passes as narrower" $ do
      -- A 0x21 structure promises a 16-byte UUID; truncated to two
      -- bytes it must NOT parse as the 16-bit UUID those bytes spell
      -- (regression: [0x80, 0x20] would otherwise read as 0x2080).
      parseBleAdvertisement (BS.pack [0x03, 0x21, 0x80, 0x20])
        @?= Left (BleAdvertisementWithErrors emptyBleAdvertisement
              (AdvertisementParseErrors
                (ServiceDataUuidTruncated
                   (ServiceDataTruncation (AdStructureOffset 0) 0x21 16 2) :| [])))
      parseBleAdvertisement (BS.pack [0x05, 0x21, 0x01, 0x02, 0x03, 0x04])
        @?= Left (BleAdvertisementWithErrors emptyBleAdvertisement
              (AdvertisementParseErrors
                (ServiceDataUuidTruncated
                   (ServiceDataTruncation (AdStructureOffset 0) 0x21 16 4) :| [])))
      parseBleAdvertisement (BS.pack [0x03, 0x20, 0x80, 0x20])
        @?= Left (BleAdvertisementWithErrors emptyBleAdvertisement
              (AdvertisementParseErrors
                (ServiceDataUuidTruncated
                   (ServiceDataTruncation (AdStructureOffset 0) 0x20 4 2) :| [])))

  , testCase "parseBleAdvertisement accumulates every defect" $
      -- Service data too short for its 16-bit UUID at offset 0, then
      -- manufacturer data too short for its company id at offset 3:
      -- all structures defective, so the salvage is empty.
      parseBleAdvertisement
          (BS.pack [0x02, 0x16, 0xED, 0x02, 0xFF, 0x53])
        @?= Left (BleAdvertisementWithErrors emptyBleAdvertisement
              (AdvertisementParseErrors
                (ServiceDataUuidTruncated
                    (ServiceDataTruncation (AdStructureOffset 0) 0x16 2 1)
                  :| [ManufacturerDataTooShort
                       (ManufacturerDataTruncation (AdStructureOffset 3) 1)])))

  , testCase "serviceDataForUuid keys on the UUID value" $ do
      let parsed = parseBleAdvertisement
            (BS.pack [0x05, 0x16, 0x80, 0x20, 0x55, 0x63])
      fmap (serviceDataForUuid kkmExtDataUuid) parsed
        @?= Right (Just (BS.pack [0x55, 0x63]))
      fmap (serviceDataForUuid
             (UUID.fromWords 0x0000FEAA 0x00001000 0x80000080 0x5F9B34FB)) parsed
        @?= Right Nothing
      -- Both platform spellings parse to the same binary key, so the
      -- old case-mismatch bug is unrepresentable.
      UUID.fromText "00002080-0000-1000-8000-00805F9B34FB"
        @?= UUID.fromText "00002080-0000-1000-8000-00805f9b34fb"

  , testCase "bleConnectionEventFromInt roundtrips all constructors" $ do
      let allEvents = [BleConnectionEstablished, BleConnectionClosed, BleConnectionFailed]
      mapM_ (\event ->
        bleConnectionEventFromInt (bleConnectionEventToInt event) @?= Just event
        ) allEvents

  , testCase "bleConnectionEventFromInt returns Nothing for unknown codes" $ do
      bleConnectionEventFromInt 3 @?= Nothing
      bleConnectionEventFromInt (-1) @?= Nothing
      bleConnectionEventFromInt 100 @?= Nothing

  , testCase "desktop stub fails connections through the C bridge" $ do
      -- No platform connect implementation is registered on desktop,
      -- so ble_connect must dispatch BleConnectionFailed back through
      -- haskellOnBleConnectionEvent, so the caller is never left hanging.
      ref <- newIORef (Nothing :: Maybe BleConnectionEvent)
      connectBleDevice ffiBleState (BleDeviceAddress "AA:BB:CC:DD:EE:FF")
        (\event -> writeIORef ref (Just event))
      result <- readIORef ref
      result @?= Just BleConnectionFailed

  , testCase "dispatchBleConnectionEvent fires registered callback" $ do
      bleState <- newBleState =<< newIORef nullPtr
      ref <- newIORef ([] :: [BleConnectionEvent])
      connectBleDevice bleState (BleDeviceAddress "11:22:33:44:55:66")
        (\event -> modifyIORef' ref (++ [event]))
      dispatchBleConnectionEvent bleState BleConnectionEstablished
      dispatchBleConnectionEvent bleState BleConnectionClosed
      events <- readIORef ref
      events @?= [BleConnectionEstablished, BleConnectionClosed]

  , testCase "dispatchBleConnectionEvent without callback is safe" $ do
      bleState <- newBleState =<< newIORef nullPtr
      -- Logs loudly to stderr but must not crash
      dispatchBleConnectionEvent bleState BleConnectionClosed

  , testCase "disconnectBleDevice keeps the connection callback" $ do
      -- The BleConnectionClosed event arrives after the disconnect
      -- call, so the callback must survive disconnectBleDevice.
      bleState <- newBleState =<< newIORef nullPtr
      ref <- newIORef (Nothing :: Maybe BleConnectionEvent)
      connectBleDevice bleState (BleDeviceAddress "11:22:33:44:55:66")
        (\event -> writeIORef ref (Just event))
      disconnectBleDevice bleState
      dispatchBleConnectionEvent bleState BleConnectionClosed
      result <- readIORef ref
      result @?= Just BleConnectionClosed

  , testCase "bleGattOperationFromInt roundtrips all constructors" $ do
      let allOperations =
            [ BleGattDiscover, BleGattRead, BleGattWrite
            , BleGattSubscribe, BleGattUnsubscribe, BleGattRequestMtu ]
      mapM_ (\operation ->
        bleGattOperationFromInt (bleGattOperationToInt operation) @?= Just operation
        ) allOperations
      bleGattOperationFromInt 6 @?= Nothing
      bleGattOperationFromInt (-1) @?= Nothing

  , testCase "characteristic property bits roundtrip every mask" $ do
      mapM_ (\bits ->
        bleCharacteristicPropertiesToBits (bleCharacteristicPropertiesFromBits bits)
          @?= bits
        ) [0 .. 15]
      bleCharacteristicPropertiesFromBits 9
        @?= [BleCharacteristicRead, BleCharacteristicNotify]

  , testCase "desktop stub fails every GATT operation through the C bridge" $ do
      -- No platform GATT implementation is registered on desktop, so
      -- every operation must come back as BleGattFailed (-1) through
      -- haskellOnBleGattResult; callers are never left waiting.
      discoverRef <- newIORef (Nothing :: Maybe (Either BleGattError [BleDiscoveredCharacteristic]))
      discoverBleServices ffiBleState (\result -> writeIORef discoverRef (Just result))
      discoverResult <- readIORef discoverRef
      discoverResult @?= Just (Left (BleGattFailed (-1)))

      readRef <- newIORef (Nothing :: Maybe (Either BleGattError BleCharacteristicValue))
      readBleCharacteristic ffiBleState testServiceUuid testCharacteristicUuid
        (\result -> writeIORef readRef (Just result))
      readResult <- readIORef readRef
      readResult @?= Just (Left (BleGattFailed (-1)))

      writeRef <- newIORef (Nothing :: Maybe (Either BleGattError ()))
      writeBleCharacteristic ffiBleState testServiceUuid testCharacteristicUuid
        BleWriteWithResponse "payload" (\result -> writeIORef writeRef (Just result))
      writeResult <- readIORef writeRef
      writeResult @?= Just (Left (BleGattFailed (-1)))

      subscribeRef <- newIORef (Nothing :: Maybe (Either BleGattError ()))
      subscribeBleCharacteristic ffiBleState testServiceUuid testCharacteristicUuid
        (\_ -> pure ()) (\result -> writeIORef subscribeRef (Just result))
      subscribeResult <- readIORef subscribeRef
      subscribeResult @?= Just (Left (BleGattFailed (-1)))

      mtuRef <- newIORef (Nothing :: Maybe (Either BleGattError BleMtu))
      requestBleMtu ffiBleState (BleMtu 247) (\result -> writeIORef mtuRef (Just result))
      mtuResult <- readIORef mtuRef
      mtuResult @?= Just (Left (BleGattFailed (-1)))

  , testCase "second GATT operation while one is pending fails with BleGattBusy" $ do
      -- A null-context BleState never receives the stub's completion,
      -- so the first operation stays pending.
      bleState <- newBleState =<< newIORef nullPtr
      discoverBleServices bleState (\_ -> pure ())
      ref <- newIORef (Nothing :: Maybe (Either BleGattError BleCharacteristicValue))
      readBleCharacteristic bleState testServiceUuid testCharacteristicUuid
        (\result -> writeIORef ref (Just result))
      result <- readIORef ref
      result @?= Just (Left BleGattBusy)

  , testCase "discovery accumulates streamed characteristics in order" $ do
      bleState <- newBleState =<< newIORef nullPtr
      ref <- newIORef (Nothing :: Maybe (Either BleGattError [BleDiscoveredCharacteristic]))
      discoverBleServices bleState (\result -> writeIORef ref (Just result))
      dispatchBleCharacteristicDiscovered bleState testDiscoveredRead
      dispatchBleCharacteristicDiscovered bleState testDiscoveredEcho
      dispatchBleGattCompletion bleState BleGattCompletion
        { bgcOperation = BleGattDiscover, bgcStatusCode = 0
        , bgcPayload = "", bgcGrantedMtu = BleMtu 0 }
      result <- readIORef ref
      result @?= Just (Right [testDiscoveredRead, testDiscoveredEcho])

  , testCase "read completion delivers the payload" $ do
      bleState <- newBleState =<< newIORef nullPtr
      ref <- newIORef (Nothing :: Maybe (Either BleGattError BleCharacteristicValue))
      readBleCharacteristic bleState testServiceUuid testCharacteristicUuid
        (\result -> writeIORef ref (Just result))
      dispatchBleGattCompletion bleState BleGattCompletion
        { bgcOperation = BleGattRead, bgcStatusCode = 0
        , bgcPayload = "hatter", bgcGrantedMtu = BleMtu 0 }
      result <- readIORef ref
      result @?= Just (Right "hatter")

  , testCase "mismatched completion fails the pending operation loudly" $ do
      bleState <- newBleState =<< newIORef nullPtr
      ref <- newIORef (Nothing :: Maybe (Either BleGattError BleCharacteristicValue))
      readBleCharacteristic bleState testServiceUuid testCharacteristicUuid
        (\result -> writeIORef ref (Just result))
      dispatchBleGattCompletion bleState BleGattCompletion
        { bgcOperation = BleGattWrite, bgcStatusCode = 0
        , bgcPayload = "", bgcGrantedMtu = BleMtu 0 }
      result <- readIORef ref
      result @?= Just (Left (BleGattFailed (-2)))

  , testCase "subscription delivers notifications until unsubscribed" $ do
      bleState <- newBleState =<< newIORef nullPtr
      notificationsRef <- newIORef ([] :: [BleCharacteristicValue])
      subscribedRef <- newIORef (Nothing :: Maybe (Either BleGattError ()))
      subscribeBleCharacteristic bleState testServiceUuid testCharacteristicUuid
        (\payload -> modifyIORef' notificationsRef (++ [payload]))
        (\result -> writeIORef subscribedRef (Just result))
      dispatchBleGattCompletion bleState BleGattCompletion
        { bgcOperation = BleGattSubscribe, bgcStatusCode = 0
        , bgcPayload = "", bgcGrantedMtu = BleMtu 0 }
      subscribed <- readIORef subscribedRef
      subscribed @?= Just (Right ())
      dispatchBleNotification bleState testServiceUuid testCharacteristicUuid "one"
      dispatchBleNotification bleState testServiceUuid testCharacteristicUuid "two"
      unsubscribeBleCharacteristic bleState testServiceUuid testCharacteristicUuid
        (\_ -> pure ())
      dispatchBleGattCompletion bleState BleGattCompletion
        { bgcOperation = BleGattUnsubscribe, bgcStatusCode = 0
        , bgcPayload = "", bgcGrantedMtu = BleMtu 0 }
      -- After unsubscribing this is logged loudly but not delivered.
      dispatchBleNotification bleState testServiceUuid testCharacteristicUuid "three"
      notifications <- readIORef notificationsRef
      notifications @?= ["one", "two"]

  , testCase "notifications match subscriptions case-insensitively" $ do
      -- Apps subscribe with whatever case they wrote the UUID in;
      -- Android dispatches notifications with lowercase UUIDs and iOS
      -- with uppercase ones.
      bleState <- newBleState =<< newIORef nullPtr
      ref <- newIORef (Nothing :: Maybe BleCharacteristicValue)
      subscribeBleCharacteristic bleState testServiceUuid testCharacteristicUuid
        (\payload -> writeIORef ref (Just payload))
        (\_ -> pure ())
      dispatchBleGattCompletion bleState BleGattCompletion
        { bgcOperation = BleGattSubscribe, bgcStatusCode = 0
        , bgcPayload = "", bgcGrantedMtu = BleMtu 0 }
      dispatchBleNotification bleState
        (BleServiceUuid "50db505c-8ac4-4738-8448-3b1d9cc09cc5")
        (BleCharacteristicUuid "486f64c6-4b5f-4b3b-8aff-ede56a8b54f5")
        "lowercase"
      result <- readIORef ref
      result @?= Just "lowercase"

  , testCase "failed subscription removes the notification callback" $ do
      bleState <- newBleState =<< newIORef nullPtr
      notificationsRef <- newIORef (0 :: Int)
      subscribedRef <- newIORef (Nothing :: Maybe (Either BleGattError ()))
      subscribeBleCharacteristic bleState testServiceUuid testCharacteristicUuid
        (\_ -> modifyIORef' notificationsRef (+ 1))
        (\result -> writeIORef subscribedRef (Just result))
      dispatchBleGattCompletion bleState BleGattCompletion
        { bgcOperation = BleGattSubscribe, bgcStatusCode = 133
        , bgcPayload = "", bgcGrantedMtu = BleMtu 0 }
      subscribed <- readIORef subscribedRef
      subscribed @?= Just (Left (BleGattFailed 133))
      dispatchBleNotification bleState testServiceUuid testCharacteristicUuid "x"
      notifications <- readIORef notificationsRef
      notifications @?= 0

  , testCase "MTU completion delivers the granted value" $ do
      bleState <- newBleState =<< newIORef nullPtr
      ref <- newIORef (Nothing :: Maybe (Either BleGattError BleMtu))
      requestBleMtu bleState (BleMtu 247) (\result -> writeIORef ref (Just result))
      dispatchBleGattCompletion bleState BleGattCompletion
        { bgcOperation = BleGattRequestMtu, bgcStatusCode = 0
        , bgcPayload = "", bgcGrantedMtu = BleMtu 247 }
      result <- readIORef ref
      result @?= Just (Right (BleMtu 247))

  , testCase "completion without a pending operation is safe" $ do
      bleState <- newBleState =<< newIORef nullPtr
      -- Logs loudly to stderr but must not crash.
      dispatchBleGattCompletion bleState BleGattCompletion
        { bgcOperation = BleGattRead, bgcStatusCode = 0
        , bgcPayload = "", bgcGrantedMtu = BleMtu 0 }

  , testCase "startFilteredBleScan sends the filters and registers the scan callback" $ do
      bleState <- newBleState =<< newIORef nullPtr
      let feed = UUID.fromWords 0x0000FEED 0x00001000 0x80000080 0x5F9B34FB
          filters = BleScanService testServiceUuid
            :| [BleScanServiceData feed "\x2A\x63", BleScanManufacturerData (ManufacturerId 76) ""]
      ((), sent) <- captureStderr (startFilteredBleScan bleState filters (\_ -> pure ()))
      assertBool sent $ unlines
        [ "ble_start_scan(filters=service 50DB505C-8AC4-4738-8448-3B1D9CC09CC5"
        , "service-data 0000feed-0000-1000-8000-00805f9b34fb 2a63"
        , "manufacturer-data 76 ) -> no-op" ] `isInfixOf` sent
      maybeCallback <- readIORef (blesScanCallback bleState)
      case maybeCallback of
        Nothing -> assertFailure "callback should be Just after startFilteredBleScan"
        Just _  -> pure ()
  ]

-- | Fixed UUIDs used by the GATT unit tests.
testServiceUuid :: BleServiceUuid
testServiceUuid = "50DB505C-8AC4-4738-8448-3B1D9CC09CC5"

testCharacteristicUuid :: BleCharacteristicUuid
testCharacteristicUuid = "486F64C6-4B5F-4B3B-8AFF-EDE56A8B54F5"

testDiscoveredRead :: BleDiscoveredCharacteristic
testDiscoveredRead = BleDiscoveredCharacteristic
  { bdcService        = testServiceUuid
  , bdcCharacteristic = testCharacteristicUuid
  , bdcProperties     = [BleCharacteristicRead]
  }

testDiscoveredEcho :: BleDiscoveredCharacteristic
testDiscoveredEcho = BleDiscoveredCharacteristic
  { bdcService        = testServiceUuid
  , bdcCharacteristic = "8CB7C0F4-3B97-4653-9E4F-6F02BF97C7FB"
  , bdcProperties     = [BleCharacteristicWrite, BleCharacteristicNotify]
  }

-- | Dialog tests.
dialogTests :: DialogState -> TestTree
dialogTests ffiDialogState = sequentialTestGroup "Dialog" AllFinish
  [ testCase "showDialog registers callback and desktop stub fires button1" $ do
      ref <- newIORef (Nothing :: Maybe DialogAction)
      showDialog ffiDialogState
        DialogConfig
          { dcTitle   = "Test Alert"
          , dcMessage = "A test message"
          , dcButton1 = "OK"
          , dcButton2 = Nothing
          , dcButton3 = Nothing
          }
        (\action -> writeIORef ref (Just action))
      result <- readIORef ref
      result @?= Just DialogButton1

  , testCase "dispatchDialogResult fires registered callback" $
      heardFrom (\requests -> dispatchDialogResult requests 0 1) >>= (@?= [DialogButton2])

  , testCase "dialogActionFromInt round-trips" $ do
      dialogActionFromInt 0 @?= Just DialogButton1
      dialogActionFromInt 1 @?= Just DialogButton2
      dialogActionFromInt 2 @?= Just DialogButton3
      dialogActionFromInt 3 @?= Just DialogDismissed
      dialogActionFromInt 4 @?= Nothing
      dialogActionFromInt (-1) @?= Nothing
      dialogActionFromInt 100 @?= Nothing
  ]

authSessionTests :: AuthSessionState -> TestTree
authSessionTests ffiAuthSessionState = sequentialTestGroup "AuthSession" AllFinish
  [ testCase "desktop stub returns success with fake redirect URL" $ do
      ref <- newIORef (Nothing :: Maybe AuthSessionResult)
      startAuthSession ffiAuthSessionState
        "https://example.com/auth?client_id=demo"
        "hatter"
        (\result -> writeIORef ref (Just result))
      result <- readIORef ref
      case result of
        Just (AuthSessionSuccess redirectUrl) -> do
          assertBool "redirect URL contains scheme" ("hatter://" `Text.isPrefixOf` redirectUrl)
          assertBool "redirect URL contains code param" ("code=DESKTOP_STUB_CODE" `Text.isInfixOf` redirectUrl)
        _ -> assertFailure $ "expected AuthSessionSuccess, got: " ++ show result

  , testCase "dispatchAuthSessionResult fires Success callback with redirect URL" $
      heardFrom (\requests -> dispatchAuthSessionResult requests 0 0 (Just "myapp://cb?code=abc") Nothing)
        >>= (@?= [AuthSessionSuccess "myapp://cb?code=abc"])

  , testCase "dispatchAuthSessionResult fires Error callback with message" $
      heardFrom (\requests -> dispatchAuthSessionResult requests 0 2 Nothing (Just "network error"))
        >>= (@?= [AuthSessionError "network error"])

  , testCase "authSessionResultFromInt roundtrips valid codes" $ do
      authSessionResultFromInt 0 (Just "url") Nothing @?= Just (AuthSessionSuccess "url")
      authSessionResultFromInt 1 Nothing Nothing @?= Just AuthSessionCancelled
      authSessionResultFromInt 2 Nothing (Just "err") @?= Just (AuthSessionError "err")

  , testCase "authSessionResultFromInt rejects unknown codes" $ do
      authSessionResultFromInt 3 Nothing Nothing @?= Nothing
      authSessionResultFromInt (-1) Nothing Nothing @?= Nothing
      authSessionResultFromInt 100 Nothing Nothing @?= Nothing
  ]

locationTests :: TestTree
locationTests = testGroup "Location"
  [ testCase "desktop stub dispatches fixed location on startLocationUpdates" $ do
      app <- makeSimpleApp (\_userState -> pure (Text TextConfig { tcLabel = "dummy", tcFontConfig = Nothing, tcTextColor = Nothing }))
      ctxPtr <- newAppContext app
      appCtx <- derefAppContext ctxPtr
      let locationState = userLocationState (acUserState appCtx)
      ref <- newIORef (Nothing :: Maybe LocationData)
      startLocationUpdates locationState (\loc -> writeIORef ref (Just loc))
      result <- readIORef ref
      case result of
        Nothing -> assertFailure "callback should have been fired by desktop stub"
        Just loc -> do
          ldLatitude loc @?= 52.37
          ldLongitude loc @?= 4.90
          ldAltitude loc @?= 0.0
          ldAccuracy loc @?= 10.0
      freeAppContext ctxPtr

  , testCase "dispatchLocationUpdate fires callback with correct LocationData" $ do
      locationState <- newLocationState =<< newIORef nullPtr
      ref <- newIORef (Nothing :: Maybe LocationData)
      writeIORef (lsUpdateCallback locationState) (Just (\loc -> writeIORef ref (Just loc)))
      dispatchLocationUpdate locationState 48.86 2.35 35.0 5.0
      result <- readIORef ref
      case result of
        Nothing -> assertFailure "callback should have been fired"
        Just loc -> do
          ldLatitude loc @?= 48.86
          ldLongitude loc @?= 2.35
          ldAltitude loc @?= 35.0
          ldAccuracy loc @?= 5.0

  , testCase "dispatchLocationUpdate with no active listener is no-op" $ do
      locationState <- newLocationState =<< newIORef nullPtr
      dispatchLocationUpdate locationState 0.0 0.0 0.0 0.0

  , testCase "stopLocationUpdates clears callback" $ do
      app <- makeSimpleApp (\_userState -> pure (Text TextConfig { tcLabel = "dummy", tcFontConfig = Nothing, tcTextColor = Nothing }))
      ctxPtr <- newAppContext app
      appCtx <- derefAppContext ctxPtr
      let locationState = userLocationState (acUserState appCtx)
      startLocationUpdates locationState (\_ -> pure ())
      stopLocationUpdates locationState
      maybeCb <- readIORef (lsUpdateCallback locationState)
      case maybeCb of
        Nothing -> pure ()
        Just _  -> assertFailure "callback should be Nothing after stopLocationUpdates"
      freeAppContext ctxPtr

  , testCase "startLocationUpdates replaces existing callback" $ do
      app <- makeSimpleApp (\_userState -> pure (Text TextConfig { tcLabel = "dummy", tcFontConfig = Nothing, tcTextColor = Nothing }))
      ctxPtr <- newAppContext app
      appCtx <- derefAppContext ctxPtr
      let locationState = userLocationState (acUserState appCtx)
      refOld <- newIORef (0 :: Int)
      refNew <- newIORef (0 :: Int)
      writeIORef (lsUpdateCallback locationState) (Just (\_ -> modifyIORef' refOld (+ 1)))
      startLocationUpdates locationState (\_ -> modifyIORef' refNew (+ 1))
      oldCount <- readIORef refOld
      newCount <- readIORef refNew
      oldCount @?= 0
      newCount @?= 1
      freeAppContext ctxPtr
  ]

notificationTests :: TestTree
notificationTests = testGroup "Notification"
  [ testCase "a line's newlines don't make more lines" $ do
      ((), shown) <- captureStderr $ showNotification Notification
        { notificationKey = "chat", notificationChannel = "Messages", notificationIcon = "icon"
        , notificationTitle = "Alice", notificationLines = ["hi", "two\nlines"]
        , notificationKind = MessageNotification }
      assertBool shown ("show chat: Alice\nhi\ntwo lines\n" `isInfixOf` shown)

  , testCase "updating a notification is quiet" $ do
      ((), shown) <- captureStderr $ updateNotification Notification
        { notificationKey = "chat", notificationChannel = "Messages", notificationIcon = "icon"
        , notificationTitle = "Alice", notificationLines = ["hi"], notificationKind = MessageNotification }
      assertBool shown ("show chat: Alice (quietly)\nhi\n" `isInfixOf` shown)
  ]

bottomSheetTests :: BottomSheetState -> TestTree
bottomSheetTests ffiBottomSheetState = sequentialTestGroup "BottomSheet" AllFinish
  [ testCase "showBottomSheet registers callback and desktop stub selects first item" $ do
      ref <- newIORef (Nothing :: Maybe BottomSheetAction)
      showBottomSheet ffiBottomSheetState
        BottomSheetConfig
          { bscTitle = "Actions"
          , bscItems = ["Edit", "Delete", "Share"]
          }
        (\action -> writeIORef ref (Just action))
      result <- readIORef ref
      result @?= Just (BottomSheetItemSelected 0)

  , testCase "an item's newlines don't make more items" $ do
      ((), shown) <- captureStderr $ showBottomSheet ffiBottomSheetState
        BottomSheetConfig { bscTitle = "Who", bscItems = ["Alice", "Bob\nthe second"] }
        (\_ -> pure ())
      assertBool shown ("items=\"Alice\nBob the second\")" `isInfixOf` shown)

  , testCase "dispatchBottomSheetResult fires ItemSelected callback" $
      heardFrom (\requests -> dispatchBottomSheetResult requests 0 2) >>= (@?= [BottomSheetItemSelected 2])

  , testCase "bottomSheetActionFromInt roundtrips valid codes" $ do
      bottomSheetActionFromInt 0 @?= Just (BottomSheetItemSelected 0)
      bottomSheetActionFromInt 1 @?= Just (BottomSheetItemSelected 1)
      bottomSheetActionFromInt 5 @?= Just (BottomSheetItemSelected 5)
      bottomSheetActionFromInt (-1) @?= Just BottomSheetDismissed

  , testCase "bottomSheetActionFromInt rejects invalid codes" $ do
      bottomSheetActionFromInt (-2) @?= Nothing
      bottomSheetActionFromInt (-100) @?= Nothing
  ]

-- | Tests for the AppContext FFI path.
cameraTests :: TestTree
cameraTests = testGroup "Camera"
  [ testCase "desktop stub dispatches success with picture on capturePhoto" $ do
      app <- makeSimpleApp (\_userState -> pure (Text TextConfig { tcLabel = "dummy", tcFontConfig = Nothing, tcTextColor = Nothing }))
      ctxPtr <- newAppContext app
      appCtx <- derefAppContext ctxPtr
      let cameraState = userCameraState (acUserState appCtx)
      ref <- newIORef (Nothing :: Maybe CameraResult)
      capturePhoto cameraState (\result -> writeIORef ref (Just result))
      maybeResult <- readIORef ref
      case maybeResult of
        Nothing -> assertFailure "callback should have been fired by desktop stub"
        Just result -> do
          crStatus result @?= CameraSuccess
          case crPicture result of
            Nothing -> assertFailure "picture should be present for photo capture"
            Just pic -> do
              pictureWidth pic @?= 1
              pictureHeight pic @?= 1
              assertBool "picture data should not be empty"
                (not (BS.null (pictureData pic)))
      freeAppContext ctxPtr

  , testCase "desktop stub dispatches success on startVideoCapture with frame/audio callbacks" $ do
      app <- makeSimpleApp (\_userState -> pure (Text TextConfig { tcLabel = "dummy", tcFontConfig = Nothing, tcTextColor = Nothing }))
      ctxPtr <- newAppContext app
      appCtx <- derefAppContext ctxPtr
      let cameraState = userCameraState (acUserState appCtx)
      completionRef <- newIORef (Nothing :: Maybe CameraResult)
      frameCount <- newIORef (0 :: Int)
      audioCount <- newIORef (0 :: Int)
      startVideoCapture cameraState
        (\_ -> modifyIORef' frameCount (+ 1))
        (\_ -> modifyIORef' audioCount (+ 1))
        (\result -> writeIORef completionRef (Just result))
      frames <- readIORef frameCount
      frames @?= 2
      audio <- readIORef audioCount
      audio @?= 1
      maybeResult <- readIORef completionRef
      case maybeResult of
        Nothing -> assertFailure "completion callback should have been fired by desktop stub"
        Just result -> do
          crStatus result @?= CameraSuccess
          crPicture result @?= Nothing
      freeAppContext ctxPtr

  , testCase "dispatchCameraResult fires callback with picture data" $
      heardFrom (\requests -> dispatchCameraResult requests 0 0 (Just "jpeg") 640 480)
        >>= (@?= [CameraDone (CameraResult CameraSuccess (Just (Picture 640 480 "jpeg")))])

  , testCase "dispatchCameraResult without image data has no picture" $
      heardFrom (\requests -> dispatchCameraResult requests 0 0 Nothing 0 0)
        >>= (@?= [CameraDone (CameraResult CameraSuccess Nothing)])

  , testCase "dispatchCameraResult with error status has no picture" $
      heardFrom (\requests -> dispatchCameraResult requests 0 4 (Just "jpeg") 1 1)
        >>= (@?= [CameraDone (CameraResult CameraError Nothing)])

  , testCase "dispatchVideoFrame fires frame callback" $
      heardFrom (\requests -> dispatchVideoFrame requests 0 "jpeg" 320 240) >>= (@?= [CameraFrame (Picture 320 240 "jpeg")])

  , testCase "dispatchAudioChunk fires audio callback" $
      heardFrom (\requests -> dispatchAudioChunk requests 0 "pcm") >>= (@?= [CameraAudio "pcm"])

  , testCase "a video's frames and sound stop with its result" $
      heardFrom (\requests -> do
        dispatchVideoFrame requests 0 "jpeg" 1 1
        dispatchCameraResult requests 0 0 Nothing 0 0
        dispatchVideoFrame requests 0 "jpeg" 1 1
        dispatchAudioChunk requests 0 "pcm")
        >>= (@?= [CameraFrame (Picture 1 1 "jpeg"), CameraDone (CameraResult CameraSuccess Nothing)])

  , testCase "cameraStatusFromInt round-trips known codes" $ do
      cameraStatusFromInt 0 @?= Just CameraSuccess
      cameraStatusFromInt 1 @?= Just CameraCancelled
      cameraStatusFromInt 2 @?= Just CameraPermissionDenied
      cameraStatusFromInt 3 @?= Just CameraUnavailable
      cameraStatusFromInt 4 @?= Just CameraError
      cameraStatusFromInt 5 @?= Nothing
      cameraStatusFromInt (-1) @?= Nothing

  , testCase "cameraSourceToInt maps sources correctly" $ do
      cameraSourceToInt CameraBack @?= 0
      cameraSourceToInt CameraFront @?= 1

  , testCase "stopCameraSession is safe when no session active" $
      stopCameraSession =<< newRequests =<< newIORef nullPtr
  ]

httpTests :: HttpState -> TestTree
httpTests ffiHttpState = sequentialTestGroup "Http" AllFinish
  [ testCase "desktop stub returns 200 OK on GET" $ do
      ref <- newIORef (Nothing :: Maybe (Either HttpError HttpResponse))
      let get = HttpRequest
            { hrMethod  = HttpGet
            , hrUrl     = "http://localhost/test"
            , hrHeaders = []
            , hrBody    = BS.empty
            }
      performRequest ffiHttpState get (\result -> writeIORef ref (Just result))
      result <- readIORef ref
      case result of
        Just (Right response) ->
          hrStatusCode response @?= 200
        _ -> assertFailure $ "expected Right HttpResponse, got: " ++ show result

  , testCase "dispatchHttpResult success fires callback with status and body" $
      heardFrom (\requests -> dispatchHttpResult requests 0 0 200 (Just "Content-Type: text/html\n") "Hi")
        >>= (@?= [Right (HttpResponse 200 [("Content-Type", "text/html")] "Hi")])

  , testCase "dispatchHttpResult network error fires Left callback" $
      heardFrom (\requests -> dispatchHttpResult requests 0 1 0 (Just "connection refused") "")
        >>= (@?= [Left (HttpNetworkError "connection refused")])

  , testCase "dispatchHttpResult timeout fires Left callback" $
      heardFrom (\requests -> dispatchHttpResult requests 0 2 0 Nothing "") >>= (@?= [Left HttpTimeout])

  , testCase "header serialization round-trips" $ do
      let headers = [("Content-Type", "application/json"), ("Authorization", "Bearer tok123")]
      let serialized = serializeHeaders headers
      let parsed = parseHeaders serialized
      parsed @?= headers

  , testCase "parseHeaders skips malformed lines" $ do
      let headerText = "Good-Header: value\nBadLine\nAnother: ok\n"
      parseHeaders headerText @?= [("Good-Header", "value"), ("Another", "ok")]

  , testCase "httpMethodToInt covers all constructors" $ do
      httpMethodToInt HttpGet @?= 0
      httpMethodToInt HttpPost @?= 1
      httpMethodToInt HttpPut @?= 2
      httpMethodToInt HttpDelete @?= 3
  ]

networkStatusTests :: TestTree
networkStatusTests = testGroup "NetworkStatus"
  [ testCase "desktop stub dispatches connected WiFi on startNetworkMonitoring" $ do
      app <- makeSimpleApp (\_userState -> pure (Text TextConfig { tcLabel = "dummy", tcFontConfig = Nothing, tcTextColor = Nothing }))
      ctxPtr <- newAppContext app
      appCtx <- derefAppContext ctxPtr
      let networkStatusState = userNetworkStatusState (acUserState appCtx)
      ref <- newIORef (Nothing :: Maybe NetworkStatus)
      startNetworkMonitoring networkStatusState (\status -> writeIORef ref (Just status))
      result <- readIORef ref
      case result of
        Nothing -> assertFailure "callback should have been fired by desktop stub"
        Just status -> do
          nsConnected status @?= True
          nsTransport status @?= TransportWifi
      freeAppContext ctxPtr

  , testCase "dispatchNetworkStatusChange fires callback with correct data" $ do
      networkStatusState <- newNetworkStatusState =<< newIORef nullPtr
      ref <- newIORef (Nothing :: Maybe NetworkStatus)
      writeIORef (nssUpdateCallback networkStatusState) (Just (\status -> writeIORef ref (Just status)))
      dispatchNetworkStatusChange networkStatusState 1 2
      result <- readIORef ref
      case result of
        Nothing -> assertFailure "callback should have been fired"
        Just status -> do
          nsConnected status @?= True
          nsTransport status @?= TransportCellular

  , testCase "dispatchNetworkStatusChange with no active listener is no-op" $ do
      networkStatusState <- newNetworkStatusState =<< newIORef nullPtr
      dispatchNetworkStatusChange networkStatusState 1 1

  , testCase "stopNetworkMonitoring clears callback" $ do
      app <- makeSimpleApp (\_userState -> pure (Text TextConfig { tcLabel = "dummy", tcFontConfig = Nothing, tcTextColor = Nothing }))
      ctxPtr <- newAppContext app
      appCtx <- derefAppContext ctxPtr
      let networkStatusState = userNetworkStatusState (acUserState appCtx)
      startNetworkMonitoring networkStatusState (\_ -> pure ())
      stopNetworkMonitoring networkStatusState
      maybeCb <- readIORef (nssUpdateCallback networkStatusState)
      case maybeCb of
        Nothing -> pure ()
        Just _  -> assertFailure "callback should be Nothing after stopNetworkMonitoring"
      freeAppContext ctxPtr

  , testCase "startNetworkMonitoring replaces existing callback" $ do
      app <- makeSimpleApp (\_userState -> pure (Text TextConfig { tcLabel = "dummy", tcFontConfig = Nothing, tcTextColor = Nothing }))
      ctxPtr <- newAppContext app
      appCtx <- derefAppContext ctxPtr
      let networkStatusState = userNetworkStatusState (acUserState appCtx)
      refOld <- newIORef (0 :: Int)
      refNew <- newIORef (0 :: Int)
      writeIORef (nssUpdateCallback networkStatusState) (Just (\_ -> modifyIORef' refOld (+ 1)))
      startNetworkMonitoring networkStatusState (\_ -> modifyIORef' refNew (+ 1))
      oldCount <- readIORef refOld
      newCount <- readIORef refNew
      oldCount @?= 0
      newCount @?= 1
      freeAppContext ctxPtr

  , testCase "networkTransportFromInt roundtrips for all transports" $
      mapM_ (\transport ->
        networkTransportFromInt (networkTransportToInt transport) @?= transport
      ) [TransportNone, TransportWifi, TransportCellular, TransportEthernet, TransportOther]

  , testCase "networkTransportFromInt maps unknown codes to TransportOther" $ do
      networkTransportFromInt 99 @?= TransportOther
      networkTransportFromInt (-1) @?= TransportOther

  , testCase "disconnected status sets nsConnected to False" $ do
      networkStatusState <- newNetworkStatusState =<< newIORef nullPtr
      ref <- newIORef (Nothing :: Maybe NetworkStatus)
      writeIORef (nssUpdateCallback networkStatusState) (Just (\status -> writeIORef ref (Just status)))
      dispatchNetworkStatusChange networkStatusState 0 0
      result <- readIORef ref
      case result of
        Nothing -> assertFailure "callback should have been fired"
        Just status -> do
          nsConnected status @?= False
          nsTransport status @?= TransportNone
  ]

platformSignInTests :: PlatformSignInState -> TestTree
platformSignInTests ffiPlatformSignInState = sequentialTestGroup "PlatformSignIn" AllFinish
  [ testCase "desktop stub returns Apple credentials" $ do
      ref <- newIORef (Nothing :: Maybe SignInResult)
      startPlatformSignIn ffiPlatformSignInState AppleSignIn
        (\result -> writeIORef ref (Just result))
      result <- readIORef ref
      case result of
        Just (SignInSuccess cred) -> do
          sicProvider cred @?= AppleSignIn
          sicUserId cred @?= "apple-stub-user-001"
          assertBool "identity token present" (sicIdentityToken cred /= Nothing)
          assertBool "email present" (sicEmail cred /= Nothing)
          assertBool "full name present" (sicFullName cred /= Nothing)
        _ -> assertFailure $ "expected SignInSuccess with Apple credentials, got: " ++ show result

  , testCase "desktop stub returns Google credentials" $ do
      ref <- newIORef (Nothing :: Maybe SignInResult)
      startPlatformSignIn ffiPlatformSignInState GoogleSignIn
        (\result -> writeIORef ref (Just result))
      result <- readIORef ref
      case result of
        Just (SignInSuccess cred) -> do
          sicProvider cred @?= GoogleSignIn
          sicUserId cred @?= "google-stub-user-001"
          assertBool "identity token present" (sicIdentityToken cred /= Nothing)
          assertBool "email present" (sicEmail cred /= Nothing)
        _ -> assertFailure $ "expected SignInSuccess with Google credentials, got: " ++ show result

  , testCase "dispatchPlatformSignInResult fires Success callback" $
      heardFrom (\requests -> dispatchPlatformSignInResult requests 0 0
        (Just "token123") (Just "user-42") (Just "user@example.com") (Just "Test User") 0)
        >>= (@?= [SignInSuccess SignInCredential
              { sicIdentityToken = Just "token123"
              , sicUserId = "user-42"
              , sicEmail = Just "user@example.com"
              , sicFullName = Just "Test User"
              , sicProvider = AppleSignIn
              }])

  , testCase "dispatchPlatformSignInResult fires Error callback with message" $
      heardFrom (\requests -> dispatchPlatformSignInResult requests 0 2 Nothing Nothing Nothing (Just "auth failed") 0)
        >>= (@?= [SignInError "auth failed"])

  , testCase "signInResultFromInt roundtrips valid codes" $ do
      case signInResultFromInt 0 (Just "tok") (Just "uid") Nothing Nothing 0 of
        Just (SignInSuccess cred) -> sicUserId cred @?= "uid"
        other -> assertFailure $ "expected SignInSuccess, got: " ++ show other
      signInResultFromInt 1 Nothing Nothing Nothing Nothing 0 @?= Just SignInCancelled
      signInResultFromInt 2 Nothing Nothing Nothing (Just "err") 0 @?= Just (SignInError "err")

  , testCase "signInResultFromInt rejects unknown codes" $ do
      signInResultFromInt 3 Nothing Nothing Nothing Nothing 0 @?= Nothing
      signInResultFromInt (-1) Nothing Nothing Nothing Nothing 0 @?= Nothing
      signInResultFromInt 100 Nothing Nothing Nothing Nothing 0 @?= Nothing

  , testCase "providerToInt and providerFromInt roundtrip" $ do
      providerFromInt (providerToInt AppleSignIn) @?= Just AppleSignIn
      providerFromInt (providerToInt GoogleSignIn) @?= Just GoogleSignIn
      providerFromInt 99 @?= Nothing
      providerFromInt (-1) @?= Nothing
  ]

-- | Only the microphone is allowed here. Everything else is missing.
absentTests :: TestTree
absentTests = sequentialTestGroup "A platform without features" AllFinish
  [ testCase "says that it has none" $ do
      onlyMicrophone
      said <- newIORef []
      let say :: Show a => a -> IO ()
          say result = modifyIORef' said (show result :)
      app <- testApp
      withAppContext app $ \ptr -> do
        user <- acUserState <$> derefAppContext ptr
        requestPermission (userPermissionState user) PermissionMicrophone say
        requestPermission (userPermissionState user) PermissionLocation say
        checkPermission PermissionLocation >>= say
        startLocationUpdates (userLocationState user) say
        startNetworkMonitoring (userNetworkStatusState user) say
        checkBleAdapter >>= say
        performRequest (userHttpState user) (HttpRequest HttpGet "http://localhost/" [] BS.empty) say
        startAuthSession (userAuthSessionState user) "http://localhost/" "app" say
        startPlatformSignIn (userPlatformSignInState user) AppleSignIn say
        capturePhoto (userCameraState user) say
        startVideoCapture (userCameraState user) say say say
        secureStorageWrite (userSecureStorageState user) "key" "value" say
        secureStorageRead (userSecureStorageState user) "key" (curry say)
        secureStorageDelete (userSecureStorageState user) "key" say
      answers <- reverse <$> readIORef said
      answers @?=
        [ "PermissionGranted"
        , "PermissionDenied"
        , "PermissionDenied"
        , "BleAdapterUnsupported"
        , "Left (HttpNetworkError \"This platform has no HTTP\")"
        , "AuthSessionError \"This platform has no sign-in pages\""
        , "SignInError \"This platform has no sign-in\""
        , "CameraResult {crStatus = CameraUnavailable, crPicture = Nothing}"
        , "CameraResult {crStatus = CameraUnavailable, crPicture = Nothing}"
        , "StorageError"
        , "(StorageError,Nothing)"
        , "StorageError"
        ]
  , testCase "shows the end of an animation at once" $ do
      onlyMicrophone
      let padded n = defaultStyle { wsPadding = Just n }
      app <- makeSimpleApp (\_ -> pure (column [Animated (linearAnimation 5 (padded 1) (padded 2)) (text "a")]))
      withAppContext app $ \ptr -> do
        ((), out) <- captureStderr (haskellRenderUI ptr)
        length (filter ("createNode" `isInfixOf`) (lines out)) @?= 2
        map (last . words) (filter ("prop=1," `isInfixOf`) (lines out)) @?= ["value=1.00)", "value=2.00)"]
        context <- derefAppContext ptr
        readIORef (ansTweens (userAnimationState (acUserState context))) >>= assertBool "should have ended" . IntMap.null
  , testCase "ignores notifications" $ do
      onlyMicrophone
      (allowed, out) <- captureStderr $
        cancelNotification "chat" *> ((,) <$> notificationsAllowed <*> fullScreenAllowed)
      allowed @?= (True, True)
      assertBool out (not ("NotificationBridge" `isInfixOf` out))
  ]
  where onlyMicrophone = c_registerAbsent (2 ^ permissionToInt PermissionMicrophone)

foreign import ccall "hatter_register_absent" c_registerAbsent :: Word32 -> IO ()
