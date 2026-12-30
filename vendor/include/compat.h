#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
@interface BluetoothManager : UIView @end
@interface CCUISensorAttributionCompactControl : UIView @end
@interface CSCoverSheetViewController : UIView @end
@interface CSHomeAffordanceView : UIView @end
@interface CSProminentSubtitleDateView : UIView @end
@interface CSTeachableMomentsContainerView : UIView @end
@interface MTMaterialView : UIView @end
@interface NCImageBrandingBadge : UIView @end
@interface NCNotificationStructuredListViewController : UIView @end
@interface PXCuratedLibraryZoomLevelControl : UIView @end
@interface SBAppSwitcherScrollView : UIView @end
@interface SBAppSwitcherSettings : UIView @end
@interface SBControlCenterController : UIView @end
@interface SBCoverSheetSystemGesturesDelegate : UIView @end
@interface SBDarkeningImageView : UIView @end
@interface SBDockView : UIView @end
@interface SBFLockScreenDateSubtitleView : UIView @end
@interface SBFloatingDockPlatterView : UIView @end
@interface SBFloatingDockSuggestionsModel : UIView @end
@interface SBFloatingDockSuggestionsViewController : UIView @end
@interface SBFloatingDockView : UIView @end
@interface SBFluidSwitcherIconImageContainerView : UIView @end
@interface SBFluidSwitcherViewController : UIView @end
@interface SBFolderBackgroundView : UIView @end
@interface SBFolderIconImageView : UIView @end
@interface SBFolderIconZoomAnimator : UIView @end
@interface SBFolderScrollAccessoryView : UIView @end
@interface SBFolderView : UIView @end
@interface SBGrabberTongue : UIView @end
@interface SBHUnlockSettings : UIView @end
@interface SBHWidgetWrapperView : UIView @end
@interface SBIconBadgeView : UIView @end
@interface SBIconController : UIView @end
@interface SBIconImageView : UIView @end
@interface SBIconListFlowExtendedLayout : UIView @end
@interface SBIconListView : UIView @end
@interface SBIconView : UIView @end
@interface SBMainSwitcherControllerCoordinator : UIView @end
@interface SBRootFolderView : UIView @end
@interface SBSearchGesture : UIView @end
@interface SBUIBiometricResource : UIView @end
@interface STUIStatusBar : UIView @end
@interface STUIStatusBarCellularNetworkTypeView : UIView @end
@interface STUIStatusBarDisplayItem : UIView @end
@interface STUIStatusBarStringView : UIView @end
@interface UIStatusBar_Base : UIView @end
@interface WGShortLookStyleButton : UIView @end
@interface _SBIconGridWrapperView : UIView @end
@interface _UICollectionViewListSeparatorView : UIView @end
@interface _UIStatusBar : UIView @end
@interface _UIStatusBarCellularItem : UIView @end
@interface _UIStatusBarCellularNetworkTypeView : UIView @end
@interface _UIStatusBarDisplayItem : UIView @end
@interface _UIStatusBarStringView : UIView @end
@interface _UIStatusBarWifiItem : UIView @end
@interface _UITableViewCellSeparatorView : UIView @end

@interface NSObject (SystemBoxCompat)
- (void)presentAnimated:(BOOL)a completion:(id)c;
- (void)presentAnimated:(BOOL)a;
- (BOOL)isPresented;
- (void)setCoverSheetPresented:(BOOL)a animated:(BOOL)b withCompletion:(id)c;
- (id)folderView;
- (BOOL)isScrolling;
- (id)iconManager;
- (void)closeFolderAnimated:(BOOL)a withCompletion:(id)c;
- (BOOL)isPlaying;
- (id)takeModeAssertionWithDetails:(id)d error:(id *)e;
- (id)invalidateAllActiveModeAssertionsWithError:(id *)e;
- (void)_systemBoxUpdateDockReflection;
- (id)bundleIdentifierToLaunch;
- (NSInteger)presentationMode;
- (id)quietModeEntry;
- (BOOL)isRingerMuted;
- (id)ringersilenceEntry;
- (id)ringerSilenceEntry;
- (BOOL)enabled;
- (void)setActiveColor:(id)c;
- (void)setInactiveColor:(id)c;
- (id)stringView;
- (id)folderController;
- (void)setBackgroundBlurEnabled:(BOOL)b;
- (void)_updateComputedTransform;
+ (id)sharedInstance;
+ (id)userRequestedAssertionDetailsWithIdentifier:(id)a modeIdentifier:(id)b lifetime:(id)c;
@end
@interface UIGestureRecognizer (SystemBoxCompat)
- (NSUInteger)tapCount;
@end

@interface _UIScrollViewScrollIndicator : UIView @end
@interface NSObject (SystemBoxCompat2)
- (id)_systemBoxBringIconAccessoryToFront;
- (id)_systemBoxFinalizeFolderIconScaleAfterContextMenu;
- (id)_systemBoxHideFolderIconBackgroundIfNeeded;
- (id)_systemBoxUpdateFirstAppOverlay;
- (id)_systemBoxUpdateHomeIconScale;
- (id)_titleTextField;
- (id)accessoryIconView;
- (BOOL)adjustsFontSizeToFitWidth;
- (id)alwaysOnHomeAffordance;
- (id)backgroundView;
- (id)centralAnimationSettings;
- (id)controlCenterGlyphContainerView;
- (id)controlCenterGrabberContainerView;
- (id)controlCenterGrabberView;
- (id)controlCenterTutorsContainerView;
- (id)currentData;
- (id)delegate;
- (id)displayItems;
- (id)dynamicHomeAffordance;
- (id)focusName;
- (id)formatter;
- (BOOL)hasPearlSupport;
- (id)icon;
- (id)iconLocation;
- (id)indirectPresentGestureRecognizer;
- (id)indirectStatusBarPullGestureRecognizer;
- (BOOL)isAnySwitcherVisible;
- (id)layoutPageControl;
- (id)masterList;
- (id)networkIconView;
- (id)networkTypeView;
- (NSInteger)numberOfLines;
- (id)pageControl;
- (void)postNotification:(id)a0;
- (id)presentGestureRecognizer;
- (id)recentIconListView;
- (void)resetAnimated:(BOOL)a0;
- (void)setPageControlAlpha:(CGFloat)a0;
- (void)setPageControlHidden:(BOOL)a0;
- (void)setPowered:(BOOL)a0;
- (void)setShadowLayer:(id)a0;
- (void)setTextColor:(id)a0;
- (id)setUpShadow;
- (id)shadowLayer;
- (id)shadowView;
- (id)staticHomeAffordance;
- (id)statusBarPullGestureRecognizer;
- (id)subtitleLabel;
- (id)targetIconView;
- (NSString *)text;
- (id)textLabel;
- (id)titleLabel;
- (id)userIconListView;
- (UIView *)view;
- (id)widthConstraint;
@end
@interface CSProminentTimeView : UIView @end
@interface MRUArtworkView : UIView @end
@interface NCNotificationListHeaderTitleView : UIView @end
@interface NCNotificationListSectionHeaderView : UIView @end
@interface NCNotificationListSectionRevealHintView : UIView @end
@interface NCNotificationListView : UIView @end
@interface NCNotificationLongLookView : UIView @end
@interface NCNotificationShortLookView : UIView @end
@interface NCToggleControl : UIView @end
@interface PLGlyphControl : UIView @end
@interface PLPlatterView : UIView @end
@interface SBFLockScreenDateSubtitleDateView : UIView @end
@interface SBFLockScreenDateView : UIView @end
@interface SBUILegibilityLabel : UIView @end
@interface _UIAnimatingLabel : UILabel @end
#import <objc/message.h>
#import <math.h>
@interface UIImage (SystemBoxCompat)
+ (id)_applicationIconImageForBundleIdentifier:(id)bid format:(NSInteger)format scale:(CGFloat)scale;
@end
float exp10f(float);
