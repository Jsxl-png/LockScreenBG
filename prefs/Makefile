include $(THEOS)/makefiles/common.mk

BUNDLE_NAME = LockScreenBGPrefs
LockScreenBGPrefs_FILES = \
	LSBGCommon.m \
	LSBGRootListController.m \
	LSBGPickerController.m \
	LSBGMaterialsController.m \
	LSBGDiagnosticController.m
LockScreenBGPrefs_INSTALL_PATH = /Library/PreferenceBundles
LockScreenBGPrefs_BUNDLE_RESOURCE_DIRS = Resources
LockScreenBGPrefs_FRAMEWORKS = UIKit Foundation PhotosUI AVFoundation
LockScreenBGPrefs_PRIVATE_FRAMEWORKS = Preferences
LockScreenBGPrefs_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -w

include $(THEOS_MAKE_PATH)/bundle.mk
