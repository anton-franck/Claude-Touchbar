#import <AppKit/AppKit.h>

// Private AppKit-API (wie MTMR/Pock): Button in der Control Strip + systemweite Touch Bar.
@interface NSTouchBarItem (Private)
+ (void)addSystemTrayItem:(NSTouchBarItem *)item NS_SWIFT_NAME(addSystemTrayItem(_:));
@end

@interface NSTouchBar (Private)
+ (void)presentSystemModalTouchBar:(NSTouchBar *)touchBar placement:(long long)placement systemTrayItemIdentifier:(NSTouchBarItemIdentifier)identifier NS_SWIFT_NAME(presentSystemModalTouchBar(_:placement:systemTrayItemIdentifier:));
+ (void)minimizeSystemModalTouchBar:(NSTouchBar *)touchBar NS_SWIFT_NAME(minimizeSystemModalTouchBar(_:));
@end
