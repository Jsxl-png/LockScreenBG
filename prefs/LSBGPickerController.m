// LSBGPickerController.m — 素材选择页（给某一处位置挑素材）
// 点素材 = 立即设为该处背景；左滑素材 = 改名 / 替换 / 删除；右上 + 或底部 = 添加导入
#import "LSBGCommon.h"
#import <AVFoundation/AVFoundation.h>

@interface LSBGPickerController : UITableViewController
@property (nonatomic, copy)   NSString *location;    // msg/opt/clr/lock/home
@property (nonatomic, strong) NSArray *items;
@property (nonatomic, copy)   NSString *currentPath;
@property (nonatomic, strong) NSMutableDictionary *thumbCache;  // itemID -> UIImage
@property (nonatomic, strong) NSOperationQueue *thumbQueue;
- (instancetype)initWithLocation:(NSString *)loc;
@end

@implementation LSBGPickerController

// 只被 NSClassFromString 引用，链接器可能剥掉类 → 用 constructor 钉住
__attribute__((constructor)) static void LSBGKeepPickerClass(void) {
    (void)[LSBGPickerController class];
}

// PSListController 体系可能往页面对象上塞私有消息 → 空实现接住，防闪退
- (void)setSpecifier:(PSSpecifier *)specifier {}
- (PSSpecifier *)specifier { return nil; }
- (void)setParentController:(id)controller {}
- (id)parentController { return nil; }
- (void)setRootController:(id)controller {}
- (id)rootController { return nil; }

- (instancetype)initWithLocation:(NSString *)loc {
    self = [self initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        self.location = loc ?: LSBG_LOC_HOME;
        _thumbCache = [NSMutableDictionary dictionary];
        _thumbQueue = [[NSOperationQueue alloc] init];
        _thumbQueue.maxConcurrentOperationCount = 4;
    }
    return self;
}
- (instancetype)initWithStyle:(UITableViewStyle)style {
    self = [super initWithStyle:style];
    if (self) self.title = @"切换素材";
    return self;
}
- (instancetype)initWithNibName:(NSString *)nib bundle:(NSBundle *)b {
    return [self initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd
                                                      target:self action:@selector(lsbgAddMenu:)];
    [self lsbgReload];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self lsbgReload];
}

- (void)lsbgReload {
    LSBGMigrateIfNeeded();
    self.items = LSBGLibraryItems();
    self.currentPath = LSBGLocationCurrentPath(self.location);
    [self.tableView reloadData];
}

#pragma mark - 缩略图

// 占位图（浅灰圆角底 + 小胶片标记），主线程直接画
- (UIImage *)lsbgPlaceholder {
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(56, 56), YES, 0);
    [[UIColor colorWithWhite:0.90 alpha:1.0] setFill];
    UIRectFill(CGRectMake(0, 0, 56, 56));
    [[UIColor colorWithWhite:0.72 alpha:1.0] setStroke];
    UIBezierPath *p = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(9, 17, 38, 22) cornerRadius:4];
    [p stroke];
    for (int i = 0; i < 3; i++) {
        UIRectFill(CGRectMake(14 + i * 10, 21, 5, 3));
    }
    UIImage *out = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return out;
}

// 居中正方形裁剪 + 缩到边长 sz
- (UIImage *)lsbgSquareThumb:(UIImage *)img size:(CGFloat)sz {
    if (!img || img.size.width <= 0 || img.size.height <= 0) return nil;
    CGFloat side = MIN(img.size.width, img.size.height);
    CGRect crop = CGRectMake((img.size.width - side) / 2, (img.size.height - side) / 2, side, side);
    CGImageRef cg = CGImageCreateWithImageInRect(img.CGImage, crop);
    UIImage *square = cg ? [UIImage imageWithCGImage:cg] : img;
    if (cg) CGImageRelease(cg);
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(sz, sz), NO, 0);
    [square drawInRect:CGRectMake(0, 0, sz, sz)];
    UIImage *out = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return out;
}

// 视频取首帧
- (UIImage *)lsbgVideoThumb:(NSString *)path {
    @try {
        AVURLAsset *asset = [AVURLAsset assetWithURL:[NSURL fileURLWithPath:path]];
        AVAssetImageGenerator *gen = [[AVAssetImageGenerator alloc] initWithAsset:asset];
        gen.appliesPreferredTrackTransform = YES;
        gen.maximumSize = CGSizeMake(240, 240);
        NSError *err = nil;
        CGImageRef cg = [gen copyCGImageAtTime:kCMTimeZero actualTime:NULL error:&err];
        if (!cg) return nil;
        UIImage *img = [UIImage imageWithCGImage:cg];
        CGImageRelease(cg);
        return img;
    } @catch (NSException *e) { return nil; }
}

- (void)lsbgLoadThumbForItem:(NSDictionary *)it indexPath:(NSIndexPath *)ip {
    NSString *iid = it[@"id"];
    NSString *path = it[@"path"];
    NSString *kind = it[@"kind"];
    if (!iid || !path) return;
    __weak typeof(self) w = self;
    [self.thumbQueue addOperationWithBlock:^{
        UIImage *img = [kind isEqualToString:@"video"] ? [self lsbgVideoThumb:path]
                                                       : [UIImage imageWithContentsOfFile:path];
        UIImage *thumb = [self lsbgSquareThumb:img size:56] ?: [self lsbgPlaceholder];
        __strong typeof(w) s = w; if (!s) return;
        @synchronized (s.thumbCache) { s.thumbCache[iid] = thumb; }
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(w) s2 = w; if (!s2) return;
            if (ip.section != 0 || ip.row >= s2.items.count) return;
            if (![s2.items[ip.row][@"id"] isEqualToString:iid]) return;   // cell 已复用给别的素材
            UITableViewCell *c = [s2.tableView cellForRowAtIndexPath:ip];
            if (c) c.imageView.image = thumb;
        });
    }];
}

#pragma mark - 表格

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return 2; }

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)section {
    return section == 0 ? self.items.count : 2;
}

- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)section {
    return section == 0 ? [NSString stringWithFormat:@"「%@」的素材", LSBGLocationName(self.location)] : @"添加新素材";
}

- (NSString *)tableView:(UITableView *)tv titleForFooterInSection:(NSInteger)section {
    if (section == 0) {
        return self.items.count
            ? [NSString stringWithFormat:@"点素材 = 立即设为「%@」的背景。\n左滑素材 = 改名 / 替换 / 删除。", LSBGLocationName(self.location)]
            : @"还没素材。点右上角 + 或下方按钮，从相册选视频 / 图片 / GIF。";
    }
    return @"添加后会立即设为当前背景，之后可随时切换或管理。";
}

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    if (ip.section == 1) {
        static NSString * const AddID = @"LSBGAddCell";
        UITableViewCell *cell = [tv dequeueReusableCellWithIdentifier:AddID];
        if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:AddID];
        cell.textLabel.text = ip.row == 0 ? @"导入视频素材" : @"导入图片素材";
        cell.detailTextLabel.text = ip.row == 0 ? @"从相册选视频（mp4 / mov）" : @"从相册选图片 / GIF";
        cell.imageView.image = nil;
        cell.accessoryType = UITableViewCellAccessoryNone;
        return cell;
    }
    static NSString * const CellID = @"LSBGItemCell";
    UITableViewCell *cell = [tv dequeueReusableCellWithIdentifier:CellID];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:CellID];
    NSDictionary *it = self.items[ip.row];
    BOOL isCur = [it[@"path"] isEqualToString:self.currentPath];
    cell.textLabel.text = it[@"name"] ?: @"未命名";
    cell.detailTextLabel.text = [NSString stringWithFormat:@"%@%@", LSBGItemDesc(it), isCur ? @" · 当前" : @""];
    cell.accessoryType = isCur ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    UIImage *cached = self.thumbCache[it[@"id"] ?: @""];
    cell.imageView.image = cached ?: [self lsbgPlaceholder];
    if (!cached) [self lsbgLoadThumbForItem:it indexPath:ip];
    return cell;
}

- (CGFloat)tableView:(UITableView *)tv heightForRowAtIndexPath:(NSIndexPath *)ip {
    return ip.section == 0 ? 68.0 : 44.0;
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];
    if (ip.section == 0) {
        [self lsbgUseItem:self.items[ip.row]];
    } else {
        [self lsbgImport:ip.row == 0 ? @"video" : @"image"];
    }
}

// 左滑管理：改名 / 替换 / 删除（六处选择页都能用）
- (UISwipeActionsConfiguration *)tableView:(UITableView *)tv trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)ip {
    if (ip.section != 0) return nil;
    NSDictionary *it = self.items[ip.row];
    __weak typeof(self) w = self;
    UIContextualAction *rename = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleNormal
                                                                         title:@"改名"
                                                                       handler:^(UIContextualAction *a, UIView *sv, void (^done)(BOOL)) {
        __strong typeof(w) s = w; if (s) [s lsbgRenameItem:it]; done(YES);
    }];
    rename.backgroundColor = [UIColor systemBlueColor];
    UIContextualAction *replace = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleNormal
                                                                          title:@"替换"
                                                                        handler:^(UIContextualAction *a, UIView *sv, void (^done)(BOOL)) {
        __strong typeof(w) s = w; if (s) [s lsbgReplaceItem:it]; done(YES);
    }];
    replace.backgroundColor = [UIColor systemOrangeColor];
    UIContextualAction *del = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive
                                                                      title:@"删除"
                                                                    handler:^(UIContextualAction *a, UIView *sv, void (^done)(BOOL)) {
        __strong typeof(w) s = w; if (s) [s lsbgDeleteItem:it]; done(YES);
    }];
    return [UISwipeActionsConfiguration configurationWithActions:@[del, replace, rename]];
}

#pragma mark - 动作

- (void)lsbgAddMenu:(id)sender {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"添加素材" message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:@"导入视频素材" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){ [self lsbgImport:@"video"]; }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"导入图片素材" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){ [self lsbgImport:@"image"]; }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.barButtonItem = self.navigationItem.rightBarButtonItem;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)lsbgUseItem:(NSDictionary *)it {
    if (![it isKindOfClass:[NSDictionary class]]) return;
    LSBGSetLocationPath(self.location, it[@"path"]);
    [LSBGBaseListController lsbgNotifyChanged];
    if (self.navigationController) [self.navigationController popViewControllerAnimated:YES];
    else LSBGToastShow([NSString stringWithFormat:@"已设为「%@」", LSBGLocationName(self.location)]);
}

- (void)lsbgImport:(NSString *)kind {
    __weak typeof(self) w = self;
    LSBGRunPicker(self, kind, ^(NSString *destPath, NSError *error) {
        __strong typeof(w) s = w;
        if (!s) return;
        if (!destPath) {
            [s lsbgAlert:@"导入失败" msg:error.localizedDescription ?: @"未知错误"];
            return;
        }
        NSString *itemID = LSBGLibraryAddFile(destPath, kind);
        if (!itemID) {
            [s lsbgAlert:@"导入失败" msg:@"无法写入素材库目录。"];
            return;
        }
        NSDictionary *it = LSBGLibraryItem(itemID);
        LSBGSetLocationPath(s.location, it[@"path"]);   // 导入即用
        [LSBGBaseListController lsbgNotifyChanged];
        [s lsbgReload];
        [s lsbgAlert:@"已添加并启用"
               msg:[NSString stringWithFormat:@"「%@」已加入素材库并设为「%@」。可左滑改名 / 删除。", it[@"name"] ?: @"", LSBGLocationName(s.location)]];
    });
}

- (void)lsbgRenameItem:(NSDictionary *)it {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"重命名素材" message:nil preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) w = self;
    [a addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.text = it[@"name"];
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
        tf.placeholder = @"给素材起个名字";
    }];
    [a addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [a addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault handler:^(UIAlertAction *ac) {
        __strong typeof(w) s = w; if (!s) return;
        NSString *n = a.textFields.firstObject.text;
        if (LSBGLibraryRename(it[@"id"], n)) {
            [s lsbgReload];
            LSBGToastShow(@"已重命名");
        } else {
            [s lsbgAlert:@"重命名失败" msg:@"素材可能已被删除。"];
        }
    }]];
    [self presentViewController:a animated:YES completion:nil];
}

- (void)lsbgReplaceItem:(NSDictionary *)it {
    NSString *kind = it[@"kind"];
    __weak typeof(self) w = self;
    LSBGRunPicker(self, kind, ^(NSString *destPath, NSError *error) {
        __strong typeof(w) s = w; if (!s) return;
        if (!destPath) {
            [s lsbgAlert:@"替换失败" msg:error.localizedDescription ?: @"未知错误"];
            return;
        }
        if (!LSBGLibraryReplaceFile(it[@"id"], destPath, kind)) {
            [s lsbgAlert:@"替换失败" msg:@"无法写入素材文件。"];
            return;
        }
        [s.thumbCache removeObjectForKey:it[@"id"] ?: @""];   // 换了文件，缩略图要重取
        [LSBGBaseListController lsbgNotifyChanged];
        [s lsbgReload];
        [s lsbgAlert:@"已替换" msg:@"素材文件已替换，名字保持不变。"];
    });
}

- (void)lsbgDeleteItem:(NSDictionary *)it {
    NSString *cur = LSBGLocationCurrentPath(self.location);
    BOOL usedHere = [cur isKindOfClass:[NSString class]] && [cur isEqualToString:it[@"path"]];
    NSString *msg = [NSString stringWithFormat:@"确定删除「%@」吗？文件会一起删掉。%@",
                     it[@"name"] ?: @"",
                     usedHere ? [NSString stringWithFormat:@"\n它正用于当前「%@」，删了这处背景会空出来。", LSBGLocationName(self.location)] : @""];
    UIAlertController *c = [UIAlertController alertControllerWithTitle:@"删除素材" message:msg preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) w = self;
    [c addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [c addAction:[UIAlertAction actionWithTitle:@"删除" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        __strong typeof(w) s = w; if (!s) return;
        [s.thumbCache removeObjectForKey:it[@"id"] ?: @""];
        LSBGLibraryDelete(it[@"id"]);
        [LSBGBaseListController lsbgNotifyChanged];
        [s lsbgReload];
    }]];
    [self presentViewController:c animated:YES completion:nil];
}

@end
