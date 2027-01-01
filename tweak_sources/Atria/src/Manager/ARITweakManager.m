//
// Created by ren7995 on 2021-04-25 12:49:07
// Copyright (c) 2021 ren7995. All rights reserved.
//

#import "ARITweakManager.h"
#import "ARIEditManager.h"

#import "../Hooks/Shared.h"

#import <objc/runtime.h>

@implementation ARITweakManager {
    BOOL _enabled;
    NSUserDefaults *_preferences;
    NSMutableOrderedSet<NSString *> *_orderedSettingKeys;
    NSMutableDictionary<NSString *, ARIOption *> *_optionsRegistry;
    NSMapTable *_listViewModelMap;
    NSUInteger _firmwareVersion;
    BOOL _deviceIPad;
    BOOL _shyLabelsInstalled;
    NSMutableDictionary *_prefCache;            // key -> value or NSNull: one question to NSUserDefaults per key
    NSMapTable *_prefixCache;                   // list view -> "PageN_" (weak keys), rebuilt every 2 s
    CFAbsoluteTime _prefixCacheTime;
    NSMapTable *_stockGrids;                    // layout configuration (weak) -> @[pc, pr, lc, lr]
    NSHashTable *_knownListViews;               // weak
    NSMapTable *_appliedGrids;                  // layout configuration (weak) -> @[cols, rows] Atria set last
    NSMapTable *_providerLayouts;               // stock layout provider (weak) -> its layouts by icon location
    NSUInteger _settingsGeneration;
}

@synthesize enabled = _enabled;
@synthesize preferences = _preferences;
@synthesize firmwareVersion = _firmwareVersion;
@synthesize deviceIPad = _deviceIPad;
@synthesize shyLabelsInstalled = _shyLabelsInstalled;
@synthesize listViewModelMap = _listViewModelMap;
@synthesize settingsGeneration = _settingsGeneration;

// Shared instance and init methods

- (instancetype)init {
    self = [super init];
    if(self) {
        // Detect iOS version and model
        UIDevice *device = [UIDevice currentDevice];
        _firmwareVersion = [[[device systemVersion] componentsSeparatedByString:@"."][0] integerValue];
        _deviceIPad = [[device model] hasPrefix:@"iPad"];
        // ShyLabels compatibility
        _shyLabelsInstalled = [[NSFileManager defaultManager] fileExistsAtPath:@THEOS_PACKAGE_INSTALL_PREFIX "/Library/MobileSubstrate/DynamicLibraries/ShyLabels.dylib"];
        // NSUserDefaults to get what values the user set
        _preferences = [[NSUserDefaults alloc] initWithSuiteName:@"me.lau.AtriaPrefs"];
        _enabled = [_preferences objectForKey:@"enabled"] ? [[_preferences objectForKey:@"enabled"] boolValue] : YES;
        _listViewModelMap = [NSMapTable mapTableWithKeyOptions:NSPointerFunctionsWeakMemory valueOptions:NSPointerFunctionsWeakMemory];
        _prefCache = [NSMutableDictionary new];
        _prefixCache = [NSMapTable weakToStrongObjectsMapTable];
        _stockGrids = [NSMapTable weakToStrongObjectsMapTable];
        _knownListViews = [NSHashTable weakObjectsHashTable];
        _appliedGrids = [NSMapTable weakToStrongObjectsMapTable];
        _providerLayouts = [NSMapTable weakToStrongObjectsMapTable];

        // Migrate old settings
        [self _migrateSettings];

        // Create settings
        _orderedSettingKeys = [[NSMutableOrderedSet alloc] initWithCapacity:50];
        _optionsRegistry = [[NSMutableDictionary alloc] init];

        [self _registerOption:@"showWelcome"
                  translation:nil
                 defaultValue:@(YES)
                   lowerLimit:0
                   upperLimit:0];
        [self _registerOption:@"showWeatherIcon"
                  translation:nil
                 defaultValue:@(YES)
                   lowerLimit:0
                   upperLimit:0];
        [self _registerOption:@"showTooltips"
                  translation:nil
                 defaultValue:@(YES)
                   lowerLimit:0
                   upperLimit:0];
        [self _registerOption:@"labelText"
                  translation:nil
                 defaultValue:@"\%GREETING\%, user"
                   lowerLimit:0
                   upperLimit:0];
        [self _registerOption:@"labelTextColor"
                  translation:nil
                 defaultValue:@"#FFFFFF"
                   lowerLimit:0
                   upperLimit:0];
        [self _registerOption:@"blurTintColor"
                  translation:nil
                 defaultValue:@"#FFFFFF"
                   lowerLimit:0
                   upperLimit:0];
        [self _registerOption:@"layoutEnabled"
                  translation:nil
                 defaultValue:@(YES)
                   lowerLimit:0
                   upperLimit:0];
        [self _registerOption:@"enableAppLibrary"
                  translation:nil
                 defaultValue:@(YES)
                   lowerLimit:0
                   upperLimit:0];
        [self _registerOption:@"saveIconState"
                  translation:nil
                 defaultValue:@(YES)
                   lowerLimit:0
                   upperLimit:0];
        [self _registerOption:@"hideLabelsAppLibrary"
                  translation:nil
                 defaultValue:@(YES)
                   lowerLimit:0
                   upperLimit:0];
        [self _registerOption:@"hideLabels"
                  translation:nil
                 defaultValue:@(YES)
                   lowerLimit:0
                   upperLimit:0];
        [self _registerOption:@"hideLabelsFolders"
                  translation:nil
                 defaultValue:@(YES)
                   lowerLimit:0
                   upperLimit:0];
        [self _registerOption:@"scaleInsideFolders"
                  translation:nil
                 defaultValue:@(YES)
                   lowerLimit:0
                   upperLimit:0];
        [self _registerOption:@"dynamicWidgetSizing"
                  translation:nil
                 defaultValue:@(YES)
                   lowerLimit:0
                   upperLimit:0];
        [self _registerOption:@"floatingDockAppLibrary"
                  translation:nil
                 defaultValue:@(YES)
                   lowerLimit:0
                   upperLimit:0];
        [self _registerOption:@"floatingDockRecents"
                  translation:nil
                 defaultValue:@(YES)
                   lowerLimit:0
                   upperLimit:0];
        [self _registerOption:@"maxFloatingDockRecents"
                  translation:nil
                 defaultValue:@(3)
                   lowerLimit:0
                   upperLimit:0];

        // Homescreen
        [self _registerOption:@"hs_rows"
                  translation:@"Rows"
                 defaultValue:@(6)
                   lowerLimit:2.0F
                   upperLimit:20.0F];
        [self _registerOption:@"hs_columns"
                  translation:@"Columns"
                 defaultValue:@(4)
                   lowerLimit:2.0F
                   upperLimit:20.0F];
        [self _registerOption:@"hs_iconScale"
                  translation:@"Icon Scale"
                 defaultValue:@(1.0)
                   lowerLimit:0.01F
                   upperLimit:2.0F];
        [self _registerOption:@"hs_widgetIconScale"
                  translation:@"Widget Scale"
                 defaultValue:@(1.0)
                   lowerLimit:0.01F
                   upperLimit:3.0F];
        [self _registerOption:@"hs_spacing_x"
                  translation:@"Icon Spacing X"
                 defaultValue:@(0)
                   lowerLimit:-100.0F
                   upperLimit:100.0F];
        [self _registerOption:@"hs_spacing_y"
                  translation:@"Icon Spacing Y"
                 defaultValue:@(0)
                   lowerLimit:-100.0F
                   upperLimit:100.0F];
        [self _registerOption:@"hs_inset_top"
                  translation:@"Top Inset"
                 defaultValue:@(0)
                   lowerLimit:-200.0F
                   upperLimit:200.0F];
        [self _registerOption:@"hs_inset_left"
                  translation:@"Left Inset"
                 defaultValue:@(0)
                   lowerLimit:-200.0F
                   upperLimit:200.0F];
        [self _registerOption:@"hs_inset_bottom"
                  translation:@"Bottom Inset"
                 defaultValue:@(0)
                   lowerLimit:-200.0F
                   upperLimit:200.0F];
        [self _registerOption:@"hs_inset_right"
                  translation:@"Right Inset"
                 defaultValue:@(0)
                   lowerLimit:-200.0F
                   upperLimit:200.0F];
        [self _registerOption:@"hs_offset_top"
                  translation:@"Page Top Offset"
                 defaultValue:@(0)
                   lowerLimit:-200.0F
                   upperLimit:200.0F];
        [self _registerOption:@"hs_offset_left"
                  translation:@"Page Left Offset"
                 defaultValue:@(0)
                   lowerLimit:-200.0F
                   upperLimit:200.0F];
        [self _registerOption:@"hs_widgetXOffset"
                  translation:@"Widget X Offset"
                 defaultValue:@(0)
                   lowerLimit:-200.0F
                   upperLimit:200.0F];
        [self _registerOption:@"hs_widgetYOffset"
                  translation:@"Widget Y Offset"
                 defaultValue:@(0)
                   lowerLimit:-200.0F
                   upperLimit:200.0F];

        // Dock options
        // For some reason, on iOS 15 only (not 13-14 or 16+), calling +isFloatingDockSupported leads to a respring loop.
        // Once SpringBoard launches, this option will be re-registered to adjust the default value if floating dock is enabled.
        [self _registerOption:@"dock_columns"
                  translation:@"Columns"
                 defaultValue:@(4)
                   lowerLimit:2.0F
                   upperLimit:20.0F];
        [self _registerOption:@"dock_rows"
                  translation:@"Rows"
                 defaultValue:@(1)
                   lowerLimit:1.0F
                   upperLimit:5.0F];
        [self _registerOption:@"dock_iconScale"
                  translation:@"Icon Scale"
                 defaultValue:@(1)
                   lowerLimit:0.01F
                   upperLimit:2.0F];
        [self _registerOption:@"dock_bg"
                  translation:@"Background Alpha"
                 defaultValue:@(1)
                   lowerLimit:0.0F
                   upperLimit:1.0F];
        [self _registerOption:@"dock_spacing_x"
                  translation:@"Icon Spacing X"
                 defaultValue:@(0)
                   lowerLimit:-100.0F
                   upperLimit:100.0F];
        [self _registerOption:@"dock_spacing_y"
                  translation:@"Icon Spacing Y"
                 defaultValue:@(0)
                   lowerLimit:-100.0F
                   upperLimit:100.0F];
        [self _registerOption:@"dock_inset_top"
                  translation:@"Top Inset"
                 defaultValue:@(0)
                   lowerLimit:-200.0F
                   upperLimit:200.0F];
        [self _registerOption:@"dock_inset_left"
                  translation:@"Left Inset"
                 defaultValue:@(0)
                   lowerLimit:-200.0F
                   upperLimit:200.0F];
        [self _registerOption:@"dock_inset_bottom"
                  translation:@"Bottom Inset"
                 defaultValue:@(0)
                   lowerLimit:-200.0F
                   upperLimit:200.0F];
        [self _registerOption:@"dock_inset_right"
                  translation:@"Right Inset"
                 defaultValue:@(0)
                   lowerLimit:-200.0F
                   upperLimit:200.0F];

        // Page labels
        [self _registerOption:@"label_textSize"
                  translation:@"Text Size"
                 defaultValue:@(27)
                   lowerLimit:1.0F
                   upperLimit:60.0F];
        [self _registerOption:@"label_inset_left"
                  translation:@"Side Inset"
                 defaultValue:@(0)
                   lowerLimit:-200.0F
                   upperLimit:200.0F];
        [self _registerOption:@"label_inset_top"
                  translation:@"Vertical Inset"
                 defaultValue:@(0)
                   lowerLimit:-200.0F
                   upperLimit:200.0F];

        // Blur background
        [self _registerOption:@"blur_alpha"
                  translation:@"Background Alpha"
                 defaultValue:@(1)
                   lowerLimit:0.0F
                   upperLimit:1.0F];
        [self _registerOption:@"blur_corner_radius"
                  translation:@"Corner Radius"
                 defaultValue:@(14)
                   lowerLimit:0.0F
                   upperLimit:100.0F];
        [self _registerOption:@"blur_intensity"
                  translation:@"Tint Intensity"
                 defaultValue:@(0.5F)
                   lowerLimit:0.0F
                   upperLimit:1.0F];

        [self _registerOption:@"blur_inset_top"
                  translation:@"Top Position"
                 defaultValue:@(0)
                   lowerLimit:-200.0F
                   upperLimit:200.0F];
        [self _registerOption:@"blur_inset_left"
                  translation:@"Left Position"
                 defaultValue:@(0)
                   lowerLimit:-200.0F
                   upperLimit:200.0F];
        [self _registerOption:@"blur_inset_bottom"
                  translation:@"Bottom Position"
                 defaultValue:@(0)
                   lowerLimit:-200.0F
                   upperLimit:200.0F];
        [self _registerOption:@"blur_inset_right"
                  translation:@"Right Position"
                 defaultValue:@(0)
                   lowerLimit:-200.0F
                   upperLimit:200.0F];

        // Page dots
        [self _registerOption:@"pagedot_offsetX"
                  translation:@"Dot X Offset"
                 defaultValue:@(0)
                   lowerLimit:-150.0F
                   upperLimit:150.0F];
        [self _registerOption:@"pagedot_offsetY"
                  translation:@"Dot Y Offset"
                 defaultValue:@(0)
                   lowerLimit:-200.0F
                   upperLimit:200.0F];
    }
    return self;
}

+ (instancetype)sharedInstance {
    static dispatch_once_t token;
    static ARITweakManager *manager;
    dispatch_once(&token, ^{
        manager = [[self alloc] init];
    });
    return manager;
}

- (void)_migrateSettings {
    // Horrible code but I just need it to work, this only runs once ever
    if([self intValueForKey:@"_settingsMigrationVersion"] >= 1) {
        return;
    }

    // Save state
    [self _migrateSettingFromKey:@"saveState" toKey:@"_saveState"];

    // Update list of per-page layout enabled list views
    NSMutableArray *perPage = [(NSArray *)[self rawValueForKey:@"_perPageListViews"] mutableCopy] ?: [NSMutableArray new];
    NSUInteger itemCount = [perPage count];
    for(NSUInteger i = 0; i < itemCount; i++) {
        NSString *newValue = [NSString stringWithFormat:@"Page%@_", [perPage[i] stringByReplacingOccurrencesOfString:@"_" withString:@""]];
        [perPage replaceObjectAtIndex:i withObject:newValue];
    }
    [self setValue:perPage forKey:@"_perPageListViews"];

    NSDictionary *dict = [_preferences dictionaryRepresentation];
    for(NSString *key in [dict allKeys]) {
        // Welcome is now renamed to label
        if([key hasPrefix:@"welcome"]) {
            NSString *newKey = [key stringByReplacingCharactersInRange:NSMakeRange(0, 7) withString:@"label"];
            [self _migrateSettingFromKey:key toKey:newKey];
            continue;
        }

        if([key length] <= 3) continue;
        // Previous per-page layout prefix was formatted as _%d_ and now is Page%d_
        NSString *sub = [key substringToIndex:3];
        if([sub hasPrefix:@"_"] && [sub hasSuffix:@"_"]) {
            NSString *newKey = [NSString
                stringWithFormat:@"Page%@_%@",
                                 [sub stringByReplacingOccurrencesOfString:@"_"
                                                                withString:@""],
                                 [key stringByReplacingOccurrencesOfString:sub
                                                                withString:@""]];
            [self _migrateSettingFromKey:key toKey:newKey];
            continue;
        }
    }

    // Set migration Version
    [self setValue:@(1) forKey:@"_settingsMigrationVersion"];
}

- (void)_migrateSettingFromKey:(NSString *)oldKey toKey:(NSString *)newKey {
    [_preferences setObject:[self rawValueForKey:oldKey] forKey:newKey];
    [_preferences removeObjectForKey:oldKey];
}

- (void)_registerOption:(NSString *)key
            translation:(NSString *)translation
           defaultValue:(id)defaultValue
             lowerLimit:(float)lower
             upperLimit:(float)upper {
    float range[] = {lower, upper};
    ARIOption *option = [[ARIOption alloc] initWithKey:key
                                           translation:translation
                                          defaultValue:defaultValue
                                                 range:range];
    if(option.accessibleWithEditor)
        [_orderedSettingKeys addObject:option.settingKey];
    [_optionsRegistry setObject:option forKey:option.settingKey];
}

// Runtime manager methods

- (void)updateLayoutForEditing:(BOOL)animated {
    NSString *editingLocation = [ARIEditManager sharedInstance].editingLocation;
    if(!editingLocation) return;

    if([editingLocation isEqualToString:@"pagedot"]) {
        // Will use cached metrics (see hook in PageDots.xm)
        [[self rootFolderView] layoutPageControlWithMetrics:NULL];
        return;
    }

    BOOL updateRoot = [editingLocation isEqualToString:@"hs"] || [editingLocation isEqualToString:@"label"] || [editingLocation isEqualToString:@"blur"];
    [self updateLayoutForRoot:updateRoot forDock:[editingLocation isEqualToString:@"dock"] animated:animated];
}

// Updates all layout

- (void)updateLayoutForRoot:(BOOL)forRoot forDock:(BOOL)forDock animated:(BOOL)animated {
    SBRootFolderView *rootFolderView = [self rootFolderView];

    void (^updateVisibleIcons)(BOOL finished) = ^void(BOOL finished) {
        SBIconListView *current = [self currentListView];
        // Update visible columns and rows for current list view. Otherwise, SB doesn't
        // update this until we start scrolling
        NSRange columns = NSMakeRange(0, [self intValueForKey:@"hs_columns" forListView:current]);
        NSRange rows = NSMakeRange(0, [self intValueForKey:@"hs_rows" forListView:current]);
        if([current respondsToSelector:@selector(setVisibleColumnRange:visibleRowRange:)]) {
            // iOS 17+: one call for both ranges
            [current setVisibleColumnRange:columns visibleRowRange:rows];
        } else {
            if([current respondsToSelector:@selector(setVisibleColumnRange:)]) [current setVisibleColumnRange:columns];
            if([current respondsToSelector:@selector(setVisibleRowRange:)]) [current setVisibleRowRange:rows];
        }
    };

    void (^applyLayout)() = ^void() {
        if(forDock) {
            // Layout dock icons and set alpha
            if(![[self class] isUsingFloatingDock]) {
                // -dockListView doesn't exist on 13 but the ivar does
                SBIconListView *listView = (SBIconListView *)[rootFolderView valueForKeyPath:@"_dockListView"];
                [[rootFolderView dockView] _atriaUpdateDockForSettingsChanged];
                [listView layoutIconsNow];
            } else {
                SBFloatingDockController *fdController = [objc_getClass("SBFloatingDockController") _atriaSharedInstance];
                // Icon list and suggestions
                [[fdController userIconListView] layoutIconsNow];
                [[fdController suggestionsIconListView] layoutIconsNow];
                SBFloatingDockViewController *fdvc = [fdController floatingDockViewController];
                // Fix for library pod icon
                if([fdvc respondsToSelector:@selector(libraryPodIconView)])
                    [[fdvc libraryPodIconView] _atriaUpdateIconContentScale];
                // Update dock background
                [[fdvc dockView] _atriaUpdateDockForSettingsChanged];
            }
        }

        if(forRoot) {
            // every home screen (iPhone Duo: cover and inner display), not only the main root folder's
            NSMutableArray<SBIconListView *> *listViews = [NSMutableArray new];
            for(SBRootFolderView *view in [self allRootFolderViews]) {
                for(SBIconListView *listView in view.iconListViews) if(![listViews containsObject:listView]) [listViews addObject:listView];
            }
            for(SBIconListView *listView in [self knownRootListViews]) {
                if(![listViews containsObject:listView]) [listViews addObject:listView];
            }
            for(SBIconListView *listView in listViews) {
                [listView layoutIconsNow];
            }
        }
    };

    // If we want animation, pass the block here. Otherwise, call the block directly
    if(animated) {
        [UIView animateWithDuration:0.6f
                              delay:0.0f
                            options:UIViewAnimationOptionCurveEaseInOut
                         animations:applyLayout
                         completion:updateVisibleIcons];
    } else {
        applyLayout();
        updateVisibleIcons(YES);
    }
}

// This lags the device somewhat, so limit this as much as possible!
- (void)relayoutEntireIconModel {
    // This will cause the entire icon model to re-layout
    [[[[objc_getClass("SBIconController") sharedInstance] iconManager] iconModel] layout];
    // In order to fix the custom widget sizing, we need to call this
    [self updateLayoutForRoot:YES forDock:NO animated:NO];
}

// Util

- (void)feedbackForButton {
    // Create a generator (just like in AppStore apps) and make it give feedback
    static UIImpactFeedbackGenerator *generator = nil;
    if(!generator) generator = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleSoft];
    [generator impactOccurred];
}

- (void)onSpringboardLaunched {
    // If floating dock is enabled, default to 6 dock columns. See explanation in init method for why this is done here.
    if([self boolValueForKey:@"forceFloatingDock"] || [[self class] isUsingFloatingDock]) {
        [self _registerOption:@"dock_columns"
                  translation:@"Columns"
                 defaultValue:@(15) // iPad Pro dock icon limit
                   lowerLimit:2.0F
                   upperLimit:20.0F];
        [self relayoutEntireIconModel];
    }

    if([[self class] isUsingFloatingDock]) {
        // Update floating dock background alpha to fix a bug specific to iOS 14
        SBFloatingDockController *fdController = [objc_getClass("SBFloatingDockController") _atriaSharedInstance];
        [[[fdController floatingDockViewController] dockView] _atriaUpdateDockForSettingsChanged];
    }
}

- (SBRootFolderController *)rootFolderController {
    SBIconController *iconController = [objc_getClass("SBIconController") sharedInstance];
    // iOS 17+ (verified on 27.2): the root folder controller lives on SBHIconManager
    SBHIconManager *iconManager = [iconController respondsToSelector:@selector(iconManager)] ? [iconController iconManager] : nil;
    if([iconManager respondsToSelector:@selector(rootFolderController)]) return [iconManager rootFolderController];
    // iOS 13-16
    if([iconController respondsToSelector:@selector(_rootFolderController)]) return [iconController _rootFolderController];
    return nil;
}

- (SBRootFolderView *)rootFolderView {
    return [[self rootFolderController] rootFolderView];
}

// View controller that hosts the editor and presents Atria's alerts/splash.
// iOS 13-16: SBIconController itself; iOS 17+: SBIconController is an NSObject, use the root folder controller.
- (UIViewController *)homeScreenViewController {
    id iconController = [objc_getClass("SBIconController") sharedInstance];
    if([iconController isKindOfClass:[UIViewController class]]) return iconController;
    return [self rootFolderController];
}

- (NSArray<SBIconListView *> *)allRootListViews {
    return [self rootFolderView].iconListViews;
}

- (NSUInteger)indexOfListView:(SBIconListView *)target {
    return [[self allRootListViews] indexOfObject:target];
}

- (SBIconListView *)firstIconListView {
    return [[self rootFolderView] firstIconListView];
}

- (SBIconListView *)currentListView {
    return [self rootFolderView].currentIconListView;
}

// Returns a string which serves as a prefix for per-page layout settings

- (NSString *)prefixForListView:(SBIconListView *)target {
    if(!target) return @"";
    // asked for every value of every icon: kept for 2 s (pages can be reordered)
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if(now - _prefixCacheTime > 2.0) { [_prefixCache removeAllObjects]; _prefixCacheTime = now; }
    NSString *prefix = [_prefixCache objectForKey:target];
    if(prefix) return prefix;
    if(!IconListIsRoot(target)) prefix = @"";
    else {
        // the page's index among the pages of its own home screen (the same page has the same index on every display)
        SBRootFolderView *rootFolderView = [self rootFolderViewContaining:target] ?: [self rootFolderView];
        prefix = [NSString stringWithFormat:@"Page%d_", (int)[rootFolderView.iconListViews indexOfObject:target]];
    }
    [_prefixCache setObject:prefix forKey:target];
    return prefix;
}

- (SBRootFolderView *)rootFolderViewContaining:(UIView *)view {
    Class cls = objc_getClass("SBRootFolderView");
    for(UIView *v = view.superview; v && cls; v = v.superview) {
        if([v isKindOfClass:cls]) return (SBRootFolderView *)v;
    }
    return nil;
}

- (void)noteListView:(SBIconListView *)listView {
    if(listView) [_knownListViews addObject:listView];
}

- (NSArray<SBIconListView *> *)knownRootListViews {
    NSMutableArray *views = [NSMutableArray new];
    for(SBIconListView *listView in [_knownListViews allObjects]) {
        if(listView.window && IconListIsRoot(listView)) [views addObject:listView];
    }
    return views;
}

- (NSArray<NSNumber *> *)_stockGridForConfiguration:(SBIconListGridLayoutConfiguration *)config {
    if(!config) return nil;
    NSArray *stock = [_stockGrids objectForKey:config];
    if(!stock) {
        stock = @[@(config.numberOfPortraitColumns), @(config.numberOfPortraitRows), @(config.numberOfLandscapeColumns), @(config.numberOfLandscapeRows)];
        [_stockGrids setObject:stock forKey:config];
    }
    return stock;
}

- (BOOL)landscapeKeepsPortraitGridForConfiguration:(SBIconListGridLayoutConfiguration *)config {
    NSArray<NSNumber *> *stock = [self _stockGridForConfiguration:config];
    if(!stock) return NO;
    NSUInteger pc = stock[0].unsignedIntegerValue, pr = stock[1].unsignedIntegerValue, lc = stock[2].unsignedIntegerValue, lr = stock[3].unsignedIntegerValue;
    return pc > 0 && pr > 0 && pc != pr && lc == pc && lr == pr;
}

// Sets the grid on `config`. Whether landscape gets the grid turned (columns <-> rows, every ordinary iPhone / iPad)
// or the same grid (iPhone Duo inner display) is what the stock numbers of `stock` say (`stock` is `config` itself,
// or the configuration `config` was copied from).
- (void)setColumns:(NSUInteger)cols rows:(NSUInteger)rows onConfiguration:(SBIconListGridLayoutConfiguration *)config stockFrom:(SBIconListGridLayoutConfiguration *)stock {
    BOOL keep = [self landscapeKeepsPortraitGridForConfiguration:stock ?: config];
#ifdef RL_TWEAK_H
    // jinsb: SpringBoard keeps a shared configuration after this tweak is gone - it gets its stock grid back then
    if(config == stock || !stock) {
        NSArray<NSNumber *> *s = [self _stockGridForConfiguration:config];
        rl_when_app_gone(config, @selector(setNumberOfPortraitColumns:), s[0].unsignedIntegerValue);
        rl_when_app_gone(config, @selector(setNumberOfPortraitRows:), s[1].unsignedIntegerValue);
        rl_when_app_gone(config, @selector(setNumberOfLandscapeColumns:), s[2].unsignedIntegerValue);
        rl_when_app_gone(config, @selector(setNumberOfLandscapeRows:), s[3].unsignedIntegerValue);
    }
#endif
    // the layout provider is asked for its layout thousands of times: nothing is sent when nothing changes
    NSArray *applied = @[@(cols), @(rows)];
    if(config == stock && [[_appliedGrids objectForKey:config] isEqual:applied]) return;
    [config setNumberOfPortraitColumns:cols];
    [config setNumberOfPortraitRows:rows];
    [config setNumberOfLandscapeColumns:keep ? cols : rows];
    [config setNumberOfLandscapeRows:keep ? rows : cols];
    if(config == stock) [_appliedGrids setObject:applied forKey:config];
}

// Obtain information about available settings

- (NSMutableOrderedSet<NSString *> *)editorSettingsKeys {
    return _orderedSettingKeys;
}

- (ARIOption *)getSettingByKey:(NSString *)key {
    return _optionsRegistry[key];
}

// Get/set preference values

// Every value is asked from NSUserDefaults once and then kept: the layout hooks read dozens of them per icon list.
- (id)_pref:(NSString *)key {
    if(!key) return nil;
    id v = _prefCache[key];
    // the label switches are in jinsb's Tweaks tab: Atria's settings bundle is not there
    if(!v) { v = ([key hasPrefix:@"hideLabels"] || [key isEqualToString:@"showWelcome"] || [key isEqualToString:@"showWeatherIcon"] ? rl_pref("Atria", key.UTF8String) : [_preferences objectForKey:key]) ?: [NSNull null]; _prefCache[key] = v; }
    return v == [NSNull null] ? nil : v;
}

- (void)invalidatePreferenceCache {
    [_prefCache removeAllObjects];
    [_prefixCache removeAllObjects];
    _settingsGeneration++;
    ARIOptionalHooksChanged();
}

- (BOOL)wantsIconScale {
    if([self floatValueForKey:@"hs_iconScale"] != 1 || [self floatValueForKey:@"dock_iconScale"] != 1 || [self floatValueForKey:@"hs_widgetIconScale"] != 1) return YES;
    return [(NSArray *)[self rawValueForKey:@"_perPageListViews"] count] > 0;
}

- (NSDictionary<NSString *, id> *)layoutsOfProvider:(id)provider {
    if(!provider) return nil;
    NSDictionary *layouts = [_providerLayouts objectForKey:provider];
    if(layouts) return layouts;
    NSMutableDictionary *found = [NSMutableDictionary new];
    for(NSString *suffix in @[@"Root", @"RootWithWidgets", @"Dock", @"FloatingDock", @"FloatingDockUtilities", @"FloatingDockSuggestions", @"Folder",
                              @"AppLibrary", @"AppLibraryCategoryPod", @"AppLibraryCategoryPodAdditionalItems", @"AppLibraryCategoryPodExpanded",
                              @"AppLibraryCategoryPodRecents", @"AppLibraryCategoryPodSuggestions", @"AppLibraryOverlay", @"AppLibrarySearch",
                              @"TodayView", @"TodayViewOverlay", @"StackConfiguration", @"WidgetConfiguration", @"AddWidgetSheet"]) {
        NSString *location = [@"SBIconLocation" stringByAppendingString:suffix];
        id layout = [provider layoutForIconLocation:location];
        if(layout) found[location] = layout;
    }
    [_providerLayouts setObject:found forKey:provider];
    return found;
}

- (NSArray<SBRootFolderView *> *)allRootFolderViews {
    NSMutableArray *views = [NSMutableArray new];
    for(id scene in [[UIApplication sharedApplication] connectedScenes]) {
        if(![scene respondsToSelector:@selector(homeScreenController)]) continue;
        id homeScreenController = [scene homeScreenController];
        SBHIconManager *iconManager = [homeScreenController respondsToSelector:@selector(iconManager)] ? [homeScreenController iconManager] : nil;
        SBRootFolderController *controller = [iconManager respondsToSelector:@selector(rootFolderController)] ? [iconManager rootFolderController] : nil;
        SBRootFolderView *view = [controller rootFolderView];
        if(view && ![views containsObject:view]) [views addObject:view];
    }
    SBRootFolderView *main = [self rootFolderView];
    if(main && ![views containsObject:main]) [views addObject:main];
    return views;
}

- (int)intValueForKey:(NSString *)key {
    return [self _pref:key]
               ? [[self _pref:key] integerValue]
               : [[_optionsRegistry objectForKey:key].defaultValue integerValue];
}

- (BOOL)boolValueForKey:(NSString *)key {
    return [self _pref:key]
               ? [[self _pref:key] boolValue]
               : [[_optionsRegistry objectForKey:key].defaultValue boolValue];
}

- (float)floatValueForKey:(NSString *)key {
    return [self _pref:key]
               ? [[self _pref:key] floatValue]
               : [[_optionsRegistry objectForKey:key].defaultValue floatValue];
}

- (id)rawValueForKey:(NSString *)key {
    return [self _pref:key] ?: [_optionsRegistry objectForKey:key].defaultValue;
}

- (void)setValue:(id)val forKey:(NSString *)key {
    if([val isEqual:_optionsRegistry[key].defaultValue]) {
        // Matches default value, remove from preferences
        [self resetValueForKey:key];
    } else {
        if(![val isEqual:[self _pref:key]])
            [_preferences setValue:val forKey:key];
        if(val) _prefCache[key] = val; else [_prefCache removeObjectForKey:key];
    }
    _settingsGeneration++;
    ARIOptionalHooksChanged();
}

- (void)resetValueForKey:(NSString *)key {
    [_preferences removeObjectForKey:key];
    _prefCache[key] = [NSNull null];
    _settingsGeneration++;
    ARIOptionalHooksChanged();
}

// Get/set preference values by icon list view
// We try to locate value for the current list view, if it exists

- (int)intValueForKey:(NSString *)key forListView:(SBIconListView *)list {
    NSString *pageKey = [NSString stringWithFormat:@"%@%@", [self prefixForListView:list], key];
    return [self _pref:pageKey] ? [[self _pref:pageKey] integerValue] : [self intValueForKey:key];
}

- (BOOL)boolValueForKey:(NSString *)key forListView:(SBIconListView *)list {
    NSString *pageKey = [NSString stringWithFormat:@"%@%@", [self prefixForListView:list], key];
    return [self _pref:pageKey] ? [[self _pref:pageKey] boolValue] : [self boolValueForKey:key];
}

- (id)rawValueForKey:(NSString *)key forListView:(SBIconListView *)list {
    NSString *pageKey = [NSString stringWithFormat:@"%@%@", [self prefixForListView:list], key];
    return [self _pref:pageKey] ?: [self rawValueForKey:key];
}

- (float)floatValueForKey:(NSString *)key forListView:(SBIconListView *)list {
    NSString *pageKey = [NSString stringWithFormat:@"%@%@", [self prefixForListView:list], key];
    return [self _pref:pageKey] ? [[self _pref:pageKey] floatValue] : [self floatValueForKey:key];
}

- (void)setValue:(id)val forKey:(NSString *)key forListView:(SBIconListView *)listView {
    if(!listView)
        [self setValue:val forKey:key];
    else
        [self setValue:val forKey:[NSString stringWithFormat:@"%@%@", [self prefixForListView:listView], key]];
}

- (void)resetValueForKey:(NSString *)key forListView:(SBIconListView *)listView {
    if(!listView)
        [self resetValueForKey:key];
    else
        [self resetValueForKey:[NSString stringWithFormat:@"%@%@", [self prefixForListView:listView], key]];
}

// Per-page layout creation/deletion and management

- (void)deleteCustomForListView:(SBIconListView *)listView {
    // Delete any keys for that list view
    NSString *prefix = [self prefixForListView:listView];
    NSDictionary *preferences = [_preferences dictionaryRepresentation];
    for(NSString *key in [preferences allKeys]) {
        if([key hasPrefix:prefix]) [self resetValueForKey:key];
    }

    NSMutableArray *perPage = [(NSArray *)[self rawValueForKey:@"_perPageListViews"] mutableCopy] ?: [NSMutableArray new];
    [perPage removeObject:prefix];
    [self setValue:perPage forKey:@"_perPageListViews"];

    [self updateLayoutForEditing:YES];
}

- (void)createCustomForListView:(SBIconListView *)listView {
    // Freeze list view settings to what the current global config is
    NSString *prefix = [self prefixForListView:listView];

    NSMutableArray *perPage = [(NSArray *)[self rawValueForKey:@"_perPageListViews"] mutableCopy] ?: [NSMutableArray new];
    [perPage addObject:prefix];
    [self setValue:perPage forKey:@"_perPageListViews"];

    for(NSString *key in _orderedSettingKeys) {
        id value = [self rawValueForKey:key];
        NSString *pageKey = [NSString stringWithFormat:@"%@%@", prefix, key];
        [_preferences setObject:value forKey:pageKey];
        if(value) _prefCache[pageKey] = value;
        _settingsGeneration++;
    }
    [self updateLayoutForEditing:YES];
}

- (BOOL)doesCustomConfigForListViewExist:(SBIconListView *)listView {
    NSArray *perPage = [self rawValueForKey:@"_perPageListViews"];
    if(!perPage) return NO;
    return [perPage containsObject:[self prefixForListView:listView]];
}

static void (*ariOptionalHooks[8])(void);
static int ariOptionalHookCount;
+ (void)registerOptionalHooks:(void (*)(void))installer {
    if(installer && ariOptionalHookCount < 8) ariOptionalHooks[ariOptionalHookCount++] = installer;
    if(installer) installer();
}
+ (BOOL)installsEveryHook { return ![self usesNativeLayout]; }
static void ARIOptionalHooksChanged(void) {
    for(int i = 0; i < ariOptionalHookCount; i++) ariOptionalHooks[i]();
}

+ (BOOL)usesNativeLabels {
    static BOOL native = NO;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        native = [self usesNativeLayout] && [objc_getClass("SBIconListGridLayoutConfiguration") instancesRespondToSelector:@selector(setShowsLabels:)];
    });
    return native;
}

+ (BOOL)usesNativeLayout {
#ifdef RL_TWEAK_H
    static BOOL native = NO;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        native = objc_getClass("SBHCustomIconListLayoutProvider") != nil
            && [objc_getClass("SBIconListView") instancesRespondToSelector:@selector(setLayoutProvider:)]
            && [objc_getClass("SBFolderView") instancesRespondToSelector:@selector(listLayoutProvider)];
    });
    return native;
#else
    return NO;
#endif
}

+ (UIInterfaceOrientation)currentDeviceOrientation {
    // SpringBoard's own interface orientation; a window scene's follows the sensor and can differ (iPhone Duo)
    id app = [UIApplication sharedApplication];
    if([app respondsToSelector:@selector(activeInterfaceOrientation)]) {
        UIInterfaceOrientation o = (UIInterfaceOrientation)[app activeInterfaceOrientation];
        if(o != UIInterfaceOrientationUnknown) return o;
    }
    return [[[UIApplication sharedApplication] windows] firstObject].windowScene.interfaceOrientation;
}

// With two displays there is no single orientation: the cover display of an iPhone Duo lays its icons out in
// portrait while the inner display is in landscape. An icon list knows the orientation it is laid out for.
+ (UIInterfaceOrientation)orientationForView:(UIView *)view {
    Class cls = objc_getClass("SBIconListView");
    for(UIView *v = view; v && cls; v = v.superview) {
        if([v isKindOfClass:cls] && [v respondsToSelector:@selector(orientation)]) {
            UIInterfaceOrientation o = (UIInterfaceOrientation)[(SBIconListView *)v orientation];
            if(o != UIInterfaceOrientationUnknown) return o;
            break;
        }
    }
    UIInterfaceOrientation o = view.window.windowScene.interfaceOrientation;
    return o != UIInterfaceOrientationUnknown ? o : [self currentDeviceOrientation];
}

+ (BOOL)isUsingFloatingDock {
    return [objc_getClass("SBFloatingDockController") isFloatingDockSupported];
}

+ (void)dismissFloatingDockIfPossible {
    if([self isUsingFloatingDock]) {
        [[objc_getClass("SBFloatingDockController") _atriaSharedInstance] _dismissFloatingDockIfPresentedAnimated:YES completionHandler:nil];
    }
}

+ (void)presentFloatingDockIfPossible {
    if([self isUsingFloatingDock]) {
        [[objc_getClass("SBFloatingDockController") _atriaSharedInstance] _presentFloatingDockIfDismissedAnimated:YES completionHandler:nil];
    }
}

@end
