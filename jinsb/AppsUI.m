//  AppsUI.m - the "Apps" tab: choose an app, choose its tweaks, inject. (The work: AppInject.m.)
#import "AppInject.h"
#import "Bridge.h"
#import "Prefs.h"
#import "Sources.h"

// The icons come from SpringBoard once per app and are kept as files; a row shows a placeholder until its icon is there.
static UIImage *fitted(UIImage *i) {
    CGRect r = CGRectMake(0, 0, 36, 36); return [[[UIGraphicsImageRenderer alloc] initWithSize:r.size] imageWithActions:^(UIGraphicsImageRendererContext *c) { [[UIBezierPath bezierPathWithRoundedRect:r cornerRadius:8] addClip]; [i drawInRect:r]; }];
}
static UIImage *app_icon(NSString *bundle, void (^later)(UIImage *)) {
    static NSCache *cache; static dispatch_queue_t q; static NSString *dir; static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSCache new]; q = dispatch_queue_create("jinsb.icons", DISPATCH_QUEUE_SERIAL);
        dir = [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES)[0] stringByAppendingPathComponent:@"icons"]; [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil]; });
    UIImage *known = [cache objectForKey:bundle]; if (known) return known;
    dispatch_async(q, ^{ @autoreleasepool {
        UIImage *i = [cache objectForKey:bundle]; NSString *p = [dir stringByAppendingPathComponent:[bundle stringByAppendingString:@".png"]];
        if (!i) { i = [UIImage imageWithContentsOfFile:p]; if (!i && !rl_app_icon(bundle, p)) i = [UIImage imageWithContentsOfFile:p]; if (i) { i = fitted(i); [cache setObject:i forKey:bundle]; } }
        if (i) dispatch_async(dispatch_get_main_queue(), ^{ later(i); }); } });
    static UIImage *blank; if (!blank) blank = [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(36, 36)] imageWithActions:^(UIGraphicsImageRendererContext *c) { [UIColor.tertiarySystemFillColor setFill]; [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, 36, 36) cornerRadius:8] fill]; }];
    return blank;
}

// ---------------- one app ----------------
@interface AppPageController : UITableViewController
- (instancetype)initWithBundle:(NSString *)bundle name:(NSString *)name;
@end
@implementation AppPageController { NSString *_bundle, *_name; NSArray<NSDictionary *> *_tweaks; BOOL _busy; }
- (instancetype)initWithBundle:(NSString *)bundle name:(NSString *)name {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) { _bundle = [bundle copy]; _name = [name copy]; self.title = name; } return self;
}
- (void)reload { _tweaks = app_tweaks(_bundle); [self.tableView reloadData]; }
- (void)viewDidLoad { [super viewDidLoad]; [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(reload) name:SourcesChanged object:nil]; }
- (void)viewWillAppear:(BOOL)animated { [super viewWillAppear:animated]; [self reload]; }
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return 2; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return s ? 1 : MAX(_tweaks.count, 1); }
- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)s { return s ? nil : T(@"Tweaks"); }
- (NSString *)tableView:(UITableView *)tv titleForFooterInSection:(NSInteger)s { return s ? T(@"The tweaks stay until the app is closed. Keep jinsb open in the background.") : nil; }
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    if (ip.section) {
        BOOL on = app_is_running_tweaks(_bundle); cell.textLabel.textAlignment = NSTextAlignmentCenter; cell.textLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
        cell.textLabel.text = _busy ? T(@"Injecting…") : on ? T(@"Open") : T(@"Inject"); cell.textLabel.textColor = _busy ? UIColor.secondaryLabelColor : self.view.tintColor; return cell; }
    if (!_tweaks.count) { cell.textLabel.text = T(@"No tweak for this app is installed"); cell.textLabel.textColor = UIColor.secondaryLabelColor; cell.selectionStyle = UITableViewCellSelectionStyleNone; return cell; }
    NSDictionary *p = _tweaks[ip.row]; NSString *identifier = p[@"id"]; BOOL settings = prefs_schema(identifier).count > 0;
    cell.textLabel.text = p[@"name"] ?: identifier; cell.detailTextLabel.text = [NSString stringWithFormat:@"%@%@", p[@"version"] ?: @"", settings ? [@" · " stringByAppendingString:T(@"Settings")] : @""]; cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
    cell.selectionStyle = settings ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
    UISwitch *sw = [UISwitch new]; sw.on = rl_tweak_on(identifier);
    [sw addAction:[UIAction actionWithHandler:^(UIAction *a) { BOOL on = ((UISwitch *)a.sender).on; rl_tweak_set(identifier, on);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ tweak_script_set_active(identifier, on); }); }] forControlEvents:UIControlEventValueChanged];
    cell.accessoryView = sw; return cell;
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];
    if (!ip.section) { if (!_tweaks.count) return; NSDictionary *p = _tweaks[ip.row]; if (!prefs_schema(p[@"id"]).count) return;
        TweakPrefsViewController *page = [[TweakPrefsViewController alloc] initWithTweak:p[@"id"]]; page.title = p[@"name"] ?: p[@"id"]; [self.navigationController pushViewController:page animated:YES]; return; }
    if (_busy) return; _busy = YES; [self reload];
    app_inject(_bundle, ^(NSString *error) { self->_busy = NO; [self reload]; if (!error) return;
        UIAlertController *a = [UIAlertController alertControllerWithTitle:self->_name message:error preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:T(@"OK") style:UIAlertActionStyleCancel handler:nil]]; [self presentViewController:a animated:YES completion:nil]; });
}
- (BOOL)tableView:(UITableView *)tv canEditRowAtIndexPath:(NSIndexPath *)ip { return !ip.section && _tweaks.count; }
- (UISwipeActionsConfiguration *)tableView:(UITableView *)tv trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)ip {
    if (ip.section || !_tweaks.count) return nil; NSString *identifier = _tweaks[ip.row][@"id"];
    return [UISwipeActionsConfiguration configurationWithActions:@[[UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive title:T(@"Remove") handler:^(UIContextualAction *a, UIView *v, void (^done)(BOOL)) { sources_uninstall(identifier); done(YES); }]]];
}
@end

// ---------------- the apps ----------------
@implementation AppsViewController { NSArray<TargetApp *> *_with, *_others; }
- (instancetype)init { return [super initWithStyle:UITableViewStyleInsetGrouped]; }
- (void)viewDidLoad { [super viewDidLoad]; self.title = T(@"Apps"); [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(reload) name:SourcesChanged object:nil]; }
- (void)viewWillAppear:(BOOL)animated { [super viewWillAppear:animated]; [self reload]; }
- (void)reload {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<TargetApp *> *all = app_list(); NSMutableArray *with = [NSMutableArray array], *others = [NSMutableArray array]; NSMutableSet *seen = [NSMutableSet set];
        NSUserDefaults *d = NSUserDefaults.standardUserDefaults; NSMutableDictionary *names = [([d dictionaryForKey:@"appNames"] ?: @{}) mutableCopy], *before = [names copy];      // the names of apps with tweaks, for the time before Inject
        for (TargetApp *a in all) if (a.name.length && app_tweaks(a.bundle).count) names[a.bundle] = a.name;
        if (![names isEqual:before]) [d setObject:names forKey:@"appNames"];
        for (TargetApp *a in all) { [seen addObject:a.bundle]; [app_tweaks(a.bundle).count ? with : others addObject:a]; }
        for (NSDictionary *p in sources_installed()) { NSString *b = p[@"app"]; if (![b isKindOfClass:NSString.class] || [seen containsObject:b]) continue; [seen addObject:b];       // before Inject the list of apps is empty
            TargetApp *a = [TargetApp new]; a.bundle = b; a.name = names[b] ?: b; [with addObject:a]; }
        dispatch_async(dispatch_get_main_queue(), ^{ self->_with = with; self->_others = others; [self.tableView reloadData]; }); });
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return 2; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return s ? _others.count : _with.count; }
- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)s { return s ? (_others.count ? T(@"Other apps") : nil) : T(@"With tweaks"); }
- (NSString *)tableView:(UITableView *)tv titleForFooterInSection:(NSInteger)s { return s ? nil : !g_rl_ready ? T(@"Tap Inject on the Log tab first.") : _with.count ? nil : T(@"Tweaks for apps come from the Sources tab."); }
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    TargetApp *a = (ip.section ? _others : _with)[ip.row]; UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    cell.textLabel.text = a.name; __weak UITableViewCell *shown = cell; cell.imageView.image = app_icon(a.bundle, ^(UIImage *i) { shown.imageView.image = i; }); cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator; cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
    if (!ip.section) { NSMutableArray *names = [NSMutableArray array]; for (NSDictionary *p in app_tweaks(a.bundle)) [names addObject:p[@"name"] ?: p[@"id"]];
        cell.detailTextLabel.text = [NSString stringWithFormat:@"%@%@", [names componentsJoinedByString:@", "], app_is_running_tweaks(a.bundle) ? [@" · " stringByAppendingString:T(@"running")] : @""]; }
    return cell;
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    TargetApp *a = (ip.section ? _others : _with)[ip.row]; [self.navigationController pushViewController:[[AppPageController alloc] initWithBundle:a.bundle name:a.name] animated:YES];
}
@end
