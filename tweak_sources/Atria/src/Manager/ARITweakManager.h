//
// Created by ren7995 on 2021-04-25 12:49:12
// Copyright (c) 2021 ren7995. All rights reserved.
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

#import "../Options/ARIOption.h"

// Grid size class: NSUInteger on iOS 14-16, NSString on iOS 17+. Kept as an opaque word so ARC never retains an integer.
typedef uintptr_t ARIGridSizeClass;

typedef struct SBHIconGridSize {
    short width;
    short height;
} SBHIconGridSize;

// This is the struct definition for iOS 14-15
// Note that on iOS 16, the fields are reversed
typedef struct SBIconCoordinate {
    NSInteger row;
    NSInteger col;
} SBIconCoordinate;

typedef struct SBHIconGridSizeClassSizes {
    struct SBHIconGridSize small;
    struct SBHIconGridSize medium;
    struct SBHIconGridSize large;
    struct SBHIconGridSize extraLarge;
} SBHIconGridSizeClassSizes;

typedef struct SBRootFolderViewMetrics {
    struct CGRect _field1;
    struct CGRect _field2;
    struct CGRect _field3;
    struct CGRect _field4;
    struct CGRect _field5;
    struct CGRect _field6;
    struct CGRect _field7;
    double _field8;
    struct CGRect _field9;
    struct CGRect _field10;
    struct CGRect _field11;
} SBRootFolderViewMetrics;

@interface SBIcon : NSObject
- (ARIGridSizeClass)gridSizeClass;
- (id)application;
@end

@interface SBDockView : UIView
- (void)setBackgroundAlpha:(CGFloat)alpha;
- (void)_atriaUpdateDockForSettingsChanged;
@end

@class SBIconListView;
@interface SBIconListModel : NSObject
@property (nonatomic, strong) NSString *_atriaLocation;
@property (nonatomic, strong) id folder;
- (SBIconListView *)_atriaListView;
- (void)_atriaUpdateModelGridSizes;
- (struct SBHIconGridSize)gridSize;
- (struct SBHIconGridSizeClassSizes)iconGridSizeClassSizes;          // iOS 14
- (struct SBHIconGridSize)gridSizeForGridSizeClass:(ARIGridSizeClass)arg1; // iOS 15+ (id on 17+)
- (NSUInteger)maxNumberOfIcons;
- (NSUInteger)numberOfIcons;
- (NSArray *)icons;
- (void)layout;
@end

@class SBSApplicationShortcutItem;
@interface SBIconView : UIView
@property (nonatomic, strong) SBIconListView *_atriaLastIconListView;
@property (nonatomic, strong) id icon;
@property (nonatomic, strong) UIView *contentContainerView;
@property (nonatomic, assign) BOOL allowsLabelArea;
@property (nonatomic, assign) CGFloat iconContentScale;
@property (nonatomic, assign) CGFloat iconLabelAlpha;
@property (nonatomic, assign, getter=isIconContentScalingEnabled) BOOL iconContentScalingEnabled;
@property (nonatomic, strong) NSString *location;
- (void)_updateIconImageViewAnimated:(BOOL)arg1;
- (void)_updateLabelArea;
- (void)_updateLabel;
- (BOOL)isFolderIcon;
- (CGFloat)iconImageCornerRadius;
- (void)_atriaUpdateIconContentScale;
- (void)_atriaSetupDropShadow:(BOOL)isEditing;
- (void)_atriaGenerateDropShadow:(CGRect)rect;
- (SBSApplicationShortcutItem *)_atriaGenerateItemWithTitle:(NSString *)title type:(NSString *)type;
@end

@interface UIApplication (ARISpringBoard)
- (NSInteger)activeInterfaceOrientation;
@end

@interface NSObject (ARISpringBoardScenes)
- (id)homeScreenController;     // SBWindowScene
- (id)iconManager;              // SBHomeScreenController
- (id)layoutForIconLocation:(NSString *)location;
@end

@interface SBIconListGridLayoutConfiguration : NSObject
@property (nonatomic, readwrite, assign) struct SBHIconGridSizeClassSizes iconGridSizeClassSizes;
@property (nonatomic, readwrite, assign) NSUInteger numberOfPortraitColumns;
@property (nonatomic, readwrite, assign) NSUInteger numberOfPortraitRows;
@property (nonatomic, readwrite, assign) NSUInteger numberOfLandscapeColumns;
@property (nonatomic, readwrite, assign) NSUInteger numberOfLandscapeRows;
@property (nonatomic, readwrite, assign) UIEdgeInsets portraitLayoutInsets;
@property (nonatomic, readwrite, assign) UIEdgeInsets landscapeLayoutInsets;
@property (nonatomic, readwrite, assign) BOOL showsLabels;      // iOS 17+
@end

@interface SBIconListFlowExtendedLayout : NSObject
@property (nonatomic, strong) SBIconListGridLayoutConfiguration *layoutConfiguration;
- (id)initWithLayoutConfiguration:(SBIconListGridLayoutConfiguration *)config;
@end

@interface SBIconListViewLayoutMetrics : NSObject
@property (nonatomic, assign) UIEdgeInsets iconInsets;
@property (nonatomic, assign) CGSize alignmentIconSize;
@end

@class SBIcon;
@class ARILabelView;
@class ARIBackgroundView;
@interface SBIconListView : UIView
@property (nonatomic, assign, getter=isEditing, nonatomic) BOOL editing;
@property (nonatomic, strong) NSString *iconLocation;
@property (nonatomic, assign) SBIconListFlowExtendedLayout *layout;
@property (nonatomic, assign) CGFloat iconContentScale;
@property (nonatomic, assign) UIEdgeInsets additionalLayoutInsets; // iOS 14+
@property (nonatomic, assign) UIEdgeInsets layoutInsets;           // iOS 13

@property (nonatomic, strong) ARILabelView *_atriaPageLabel;
@property (nonatomic, strong) ARIBackgroundView *_atriaBackground;
@property (nonatomic, strong) UITapGestureRecognizer *_atriaTap;
@property (nonatomic, strong) SBIconListFlowExtendedLayout *_atriaCachedLayout;
@property (nonatomic, strong) SBIconListFlowExtendedLayout *_originalLayout;
@property (nonatomic, assign) BOOL _atriaNeedsLayout;
- (void)_atriaBeginEditing;
- (void)_atriaUpdateLayoutCache;
- (void)_atriaApplyLabels:(NSString *)location;
- (void)_atriaRefreshLabels;

- (NSArray<SBIconView *> *)icons;
- (SBIconListViewLayoutMetrics *)layoutMetrics;
- (SBIcon *)iconAtCoordinate:(struct SBIconCoordinate)co metrics:(id)metrics;
- (struct SBIconCoordinate)coordinateForIcon:(id)icon;
- (CGPoint)originForIconAtCoordinate:(struct SBIconCoordinate)co metrics:(id)metrics;
- (CGPoint)centerForIconCoordinate:(struct SBIconCoordinate)co metrics:(id)metrics;
- (CGSize)iconImageSizeForGridSizeClass:(ARIGridSizeClass)size;
- (CGSize)effectiveIconSpacing;
- (SBIconListModel *)model;
- (struct SBHIconGridSize)iconGridSizeForClass:(ARIGridSizeClass)cls;
- (void)setVisibleColumnRange:(NSRange)range;
- (void)setVisibleRowRange:(NSRange)range;
- (void)setVisibleColumnRange:(NSRange)columns visibleRowRange:(NSRange)rows; // iOS 17+
- (void)layoutIconsNow;
- (NSInteger)orientation;      // the interface orientation the list is laid out for
@property (retain, nonatomic) id layoutProvider;
@property (nonatomic, strong) id _atriaStockProvider;
@property (nonatomic, strong) id _atriaNativeProvider;
@property (nonatomic, strong) NSString *_atriaLayoutSignature;
- (void)_atriaEnsureNativeLayout;
@end

@interface SBHCustomIconListLayoutProvider : NSObject
- (id)initWithListLayouts:(NSDictionary *)layouts defaultLayout:(id)layout;
@end

@interface SBRootFolderView : UIView
@property (nonatomic, readonly, strong) NSArray<SBIconListView *> *iconListViews;
@property (nonatomic, strong) UIView *pageControl; // SBIconListPageControl
@property (nonatomic, strong) UIView *scrollAccessoryView;
- (void)layoutPageControlWithMetrics:(const struct SBRootFolderViewMetrics *)metrics;
- (SBIconListView *)currentIconListView;
- (SBIconListView *)firstIconListView;
- (SBDockView *)dockView;
- (id)listLayoutProvider;
@end

@interface SBRootFolderController : UIViewController
- (SBRootFolderView *)rootFolderView;
@end

@interface SBHIconManager : NSObject
@property (nonatomic, assign, getter=isEditing) BOOL editing;
- (SBIconListModel *)iconModel;
- (SBRootFolderController *)rootFolderController; // iOS 17+ (SBIconController lost -_rootFolderController)
- (BOOL)relayout;
@end

@interface SBFloatingDockView : UIView
@property (nonatomic, strong) UIView *backgroundView;
- (void)_atriaUpdateDockForSettingsChanged;
@end

@interface SBFloatingDockViewController : UIViewController
- (SBFloatingDockView *)dockView;
- (SBIconView *)libraryPodIconView;
@end

@interface SBFloatingDockController : NSObject
- (id)initWithIconController:(id)arg1;                      // iOS 13-15
- (id)initWithWindowScene:(id)arg1 iconController:(id)arg2; // iOS 16+
- (void)_dismissFloatingDockIfPresentedAnimated:(BOOL)arg1 completionHandler:(id)arg2;
- (void)_presentFloatingDockIfDismissedAnimated:(BOOL)arg1 completionHandler:(id)arg2;
- (SBIconListView *)userIconListView;
- (SBIconListView *)suggestionsIconListView;
- (SBFloatingDockViewController *)floatingDockViewController;
+ (BOOL)isFloatingDockSupported;
+ (SBFloatingDockController *)_atriaSharedInstance;
@end

// iOS 17+: SBIconController is an NSObject, not a UIViewController (use -[ARITweakManager homeScreenViewController])
@interface SBIconController : NSObject
- (SBFloatingDockController *)floatingDockController; // iOS 13-15 only (does not exist on 16)
- (SBRootFolderController *)_rootFolderController;
- (SBHIconManager *)iconManager;
+ (SBIconController *)sharedInstance;
@end

@interface ARITweakManager : NSObject
@property (nonatomic, readonly, assign, getter=isEnabled) BOOL enabled;
@property (nonatomic, readonly, strong) NSUserDefaults *preferences;
@property (nonatomic, readonly, strong) NSMapTable *listViewModelMap;
@property (nonatomic, readonly, assign) NSUInteger firmwareVersion;
@property (nonatomic, readonly, assign, getter=isDeviceIPad) BOOL deviceIPad;
@property (nonatomic, readonly, assign, getter=isShyLabelsInstalled) BOOL shyLabelsInstalled;
- (void)updateLayoutForEditing:(BOOL)animated;
- (void)updateLayoutForRoot:(BOOL)forRoot forDock:(BOOL)forDock animated:(BOOL)animated;
- (void)relayoutEntireIconModel;
- (void)feedbackForButton;
- (void)onSpringboardLaunched;
- (NSUInteger)indexOfListView:(SBIconListView *)target;
- (SBRootFolderView *)rootFolderView;
- (SBRootFolderController *)rootFolderController;
- (UIViewController *)homeScreenViewController;
- (NSArray<SBIconListView *> *)allRootListViews;
- (NSString *)prefixForListView:(SBIconListView *)target;
- (SBIconListView *)currentListView;
- (SBIconListView *)firstIconListView;

// More than one home screen at a time (iPhone Duo: one per display, each with its own root folder view, layout
// provider and layout configurations; the icon model is shared)
- (SBRootFolderView *)rootFolderViewContaining:(UIView *)view;
- (void)noteListView:(SBIconListView *)listView;                 // called by the layout hook
- (NSArray<SBIconListView *> *)knownRootListViews;              // of every home screen, on screen now

// The stock grid of a layout configuration, read the first time Atria sees it (before Atria changes it).
// YES when its landscape grid is the portrait grid (iPhone Duo inner display: portrait-shaped pages side by side
// while the interface is in landscape) - rows and columns must not be exchanged for landscape then.
- (BOOL)landscapeKeepsPortraitGridForConfiguration:(SBIconListGridLayoutConfiguration *)config;
- (void)setColumns:(NSUInteger)cols rows:(NSUInteger)rows onConfiguration:(SBIconListGridLayoutConfiguration *)config stockFrom:(SBIconListGridLayoutConfiguration *)stock;
- (void)invalidatePreferenceCache;
- (BOOL)wantsIconScale;        // an icon / widget scale that is not 1, or pages with settings of their own
@property (nonatomic, readonly) NSUInteger settingsGeneration;     // goes up whenever a setting changes
- (NSDictionary<NSString *, id> *)layoutsOfProvider:(id)provider;   // icon location -> layout, for every location SpringBoard knows
- (NSArray<SBRootFolderView *> *)allRootFolderViews;                // one per home screen (display)

// Obtain information about available settings
- (NSArray<NSString *> *)editorSettingsKeys;
- (ARIOption *)getSettingByKey:(NSString *)key;

// Get/set preference values
- (int)intValueForKey:(NSString *)key;
- (float)floatValueForKey:(NSString *)key;
- (BOOL)boolValueForKey:(NSString *)key;
- (id)rawValueForKey:(NSString *)key;
- (void)setValue:(id)val forKey:(NSString *)key;
- (void)resetValueForKey:(NSString *)key;

// Get/set preference values by icon list view
- (int)intValueForKey:(NSString *)key forListView:(SBIconListView *)list;
- (BOOL)boolValueForKey:(NSString *)key forListView:(SBIconListView *)list;
- (id)rawValueForKey:(NSString *)key forListView:(SBIconListView *)list;
- (float)floatValueForKey:(NSString *)key forListView:(SBIconListView *)list;
- (void)setValue:(id)val forKey:(NSString *)key forListView:(SBIconListView *)listView;
- (void)resetValueForKey:(NSString *)key forListView:(SBIconListView *)listView;

// Per-page layout creation/deletion and management
- (void)deleteCustomForListView:(SBIconListView *)listView;
- (void)createCustomForListView:(SBIconListView *)listView;
- (BOOL)doesCustomConfigForListViewExist:(SBIconListView *)listView;

+ (instancetype)sharedInstance;
+ (UIInterfaceOrientation)currentDeviceOrientation;
+ (BOOL)usesNativeLayout;
+ (BOOL)usesNativeLabels;        // jinsb build: icon names are switched by the layout, not by a hook per icon
// Hooks that only do something when a setting is not at its default are installed when that setting is (jinsb
// build: every hooked call is a round trip to another process). A hook file registers a function that installs what
// is wanted now; it is called again whenever a setting changes.
+ (void)registerOptionalHooks:(void (*)(void))installer;
+ (BOOL)installsEveryHook;       // jinsb build: SpringBoard's own layout providers instead of the layout hooks
+ (UIInterfaceOrientation)orientationForView:(UIView *)view;       // of the icon list / display the view is in
+ (BOOL)isUsingFloatingDock;
+ (void)dismissFloatingDockIfPossible;
+ (void)presentFloatingDockIfPossible;
@end
