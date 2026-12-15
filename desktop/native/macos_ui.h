#import <AppKit/AppKit.h>
@interface ClipboardWindow : NSWindowController<NSWindowDelegate,NSTableViewDataSource,NSTableViewDelegate,NSTextViewDelegate,NSSearchFieldDelegate>
@property BOOL loggedIn;
-(void)open;
/// Close the window and keep running in the menu bar only (no Dock icon).
-(void)hide;
-(void)clear;
-(void)invalidateDetail;
-(void)status:(NSString*)text;
-(void)beginHistory;
-(void)addId:(NSString*)identifier label:(NSString*)label;
-(void)endHistoryWithTotal:(NSInteger)total hasMore:(BOOL)hasMore;
-(void)detailId:(NSString*)identifier text:(NSString*)text image:(NSData*)image success:(BOOL)success;
@end
