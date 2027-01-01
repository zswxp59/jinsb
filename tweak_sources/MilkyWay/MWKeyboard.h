#import "MWHeaders.h"
@class MWWindowView;
UIView *mw_keyboard_scene_view(id scene, CGSize size, UIViewController **controller);       // SpringBoard's own view of the app, or nil
void mw_keyboard_attach(MWWindowView *window);          // the app in that window gets the keyboard when one of its text fields asks for it
void mw_keyboard_detach(NSString *bundleID);            // the window is closed, or the app has ended
