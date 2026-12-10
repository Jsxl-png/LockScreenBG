// LSBGPickerController.h — 素材选择页接口
#import <UIKit/UIKit.h>

@interface LSBGPickerController : UITableViewController
@property (nonatomic, copy)   NSString *location;    // msg/opt/clr/lock/home
@property (nonatomic, strong) NSArray *items;
@property (nonatomic, copy)   NSString *currentPath;
- (instancetype)initWithLocation:(NSString *)loc;
@end
