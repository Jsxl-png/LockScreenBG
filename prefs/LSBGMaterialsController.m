// LSBGMaterialsController.m — 素材库页（导入 / 命名 / 替换 / 删除 / 设为六处背景）
// 点素材 = 弹出「设为哪处背景」；左滑 = 管理（重命名 / 替换 / 删除）
#import "LSBGCommon.h"

@interface LSBGMaterialsController : UITableViewController
@property (nonatomic, strong) NSArray *items;
@end

@implementation LSBGMaterialsController

// 只被 NSClassFromString 引用，链接器可能剥掉类 → 用 constructor 钉住
__attribute__((constructor)) static void LSBGKeepMaterialsClass(void) {
    (void)[LSBGMaterialsController class];
}

// PSListController 体系可能往页面对象上塞私有消息 → 空实现接住，防闪退
- (void)setSpecifier:(PSSpecifier *)specifier {}
- (PSSpecifier *)specifier { return nil; }
- (void)setParentController:(id)controller {}
- (id)parentController { return nil; }
- (void)setRootController:(id)controller {}
- (id)rootController { return nil; }

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}
- (instancetype)initWithNibName:(NSString *)nib bundle:(NSBundle *)b {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"素材库";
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
    [self.tableView reloadData];
}

#pragma mark - 表格

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return 2; }

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)section {
    return section == 0 ? self.items.count : 2;
}

- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)section {
    return section == 0 ? @"我的素材" : @"导入";
}

- (NSString *)tableView:(UITableView *)tv titleForFooterInSection:(NSInteger)section {
    if (section == 0) {
        return self.items.count
            ? @"点素材 = 选择设为哪处背景（六处共用本库）。\n左滑素材 = 重命名 / 替换文件 / 删除。"
            : @"还没有素材。点右上角 + 或下方「导入」按钮，从相册选视频 / 图片 / GIF。";
    }
    return @"导入只是加入素材库，之后可在各背景处「切换素材」选用。";
}

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    if (ip.section == 1) {
        static NSString * const AddID = @"LSBGAddCell";
        UITableViewCell *cell = [tv dequeueReusableCellWithIdentifier:AddID];
        if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:AddID];
        cell.textLabel.text = ip.row == 0 ? @"导入视频素材" : @"导入图片素材";
        cell.detailTextLabel.text = ip.row == 0 ? @"从相册选视频（mp4/mov）" : @"从相册选图片 / GIF";
        cell.accessoryType = UITableViewCellAccessoryNone;
        return cell;
    }
    static NSString * const CellID = @"LSBGItemCell";
    UITableViewCell *cell = [tv dequeueReusableCellWithIdentifier:CellID];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:CellID];
    NSDictionary *it = self.items[ip.row];
    NSMutableArray *usedBy = [NSMutableArray array];
    for (NSString *loc in @[LSBG_LOC_MSG, LSBG_LOC_OPT, LSBG_LOC_CLR, LSBG_LOC_LOCK, LSBG_LOC_HOME, LSBG_LOC_CC]) {
        NSString *cur = LSBGLocationCurrentPath(loc);
        if ([cur isKindOfClass:[NSString class]] && [cur isEqualToString:it[@"path"]]) [usedBy addObject:LSBGLocationName(loc)];
    }
    cell.textLabel.text = it[@"name"] ?: @"未命名";
    cell.detailTextLabel.text = LSBGItemDesc(it);
    if (usedBy.count) cell.detailTextLabel.text = [cell.detailTextLabel.text stringByAppendingFormat:@" · 用于%@", [usedBy componentsJoinedByString:@"/"]];
    cell.accessoryType = UITableViewCellAccessoryNone;
    return cell;
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];
    if (ip.section == 0) {
        [self lsbgShowAssignActions:self.items[ip.row]];
    } else {
        [self lsbgImport:ip.row == 0 ? @"video" : @"image"];
    }
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tv trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)ip {
    if (ip.section != 0) return nil;
    NSDictionary *it = self.items[ip.row];
    UIContextualAction *manage = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleNormal
                                                                         title:@"管理"
                                                                       handler:^(UIContextualAction *a, UIView *sv, void (^done)(BOOL)) {
        [self lsbgShowItemActions:it];
        done(YES);
    }];
    manage.backgroundColor = [UIColor systemBlueColor];
    return [UISwipeActionsConfiguration configurationWithActions:@[manage]];
}

#pragma mark - 动作

- (void)lsbgAddMenu:(id)sender {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"导入素材" message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:@"导入视频素材" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){ [self lsbgImport:@"video"]; }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"导入图片素材" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){ [self lsbgImport:@"image"]; }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.barButtonItem = self.navigationItem.rightBarButtonItem;
    [self presentViewController:sheet animated:YES completion:nil];
}

// 点素材：选择设为哪处背景
- (void)lsbgShowAssignActions:(NSDictionary *)it {
    if (![it isKindOfClass:[NSDictionary class]]) return;
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:it[@"name"] ?: @"素材"
                                                                  message:@"设为哪处背景？"
                                                                   preferredStyle:UIAlertControllerStyleActionSheet];
    NSArray *locs = @[LSBG_LOC_MSG, LSBG_LOC_OPT, LSBG_LOC_CLR, LSBG_LOC_LOCK, LSBG_LOC_HOME, LSBG_LOC_CC];
    for (NSString *loc in locs) {
        BOOL isCur = [LSBGLocationCurrentPath(loc) isEqualToString:it[@"path"]];
        NSString *title = [NSString stringWithFormat:@"%@%@", isCur ? @"✓ 已是" : @"设为", LSBGLocationName(loc)];
        [sheet addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            if (!isCur) [self lsbgAssign:it to:loc];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"管理（重命名/替换/删除）" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){ [self lsbgShowItemActions:it]; }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.view;
    sheet.popoverPresentationController.sourceRect = CGRectMake(self.view.bounds.size.width/2, self.view.bounds.size.height/2, 0, 0);
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)lsbgAssign:(NSDictionary *)it to:(NSString *)loc {
    if (![it isKindOfClass:[NSDictionary class]]) return;
    LSBGSetLocationPath(loc, it[@"path"]);
    [LSBGBaseListController lsbgNotifyChanged];
    [self lsbgReload];
    LSBGToastShow([NSString stringWithFormat:@"已设为「%@」：%@", LSBGLocationName(loc), it[@"name"] ?: @""]);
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
        [s lsbgReload];
        [s lsbgAlert:@"已导入" msg:[NSString stringWithFormat:@"「%@」已加入素材库，可在各背景处「切换素材」选用。",
                                   LSBGLibraryItem(itemID)[@"name"] ?: @""]];
    });
}

- (void)lsbgShowItemActions:(NSDictionary *)it {
    if (![it isKindOfClass:[NSDictionary class]]) return;
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:it[@"name"] ?: @"素材"
                                                                  message:nil
                                                                   preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:@"重命名" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){ [self lsbgRenameItem:it]; }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"替换素材文件…" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){ [self lsbgReplaceItem:it]; }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"删除" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){ [self lsbgDeleteItem:it]; }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.view;
    sheet.popoverPresentationController.sourceRect = CGRectMake(self.view.bounds.size.width/2, self.view.bounds.size.height/2, 0, 0);
    [self presentViewController:sheet animated:YES completion:nil];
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
        __strong typeof(w) s = w;
        if (!s) return;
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
        __strong typeof(w) s = w;
        if (!s) return;
        if (!destPath) {
            [s lsbgAlert:@"替换失败" msg:error.localizedDescription ?: @"未知错误"];
            return;
        }
        if (!LSBGLibraryReplaceFile(it[@"id"], destPath, kind)) {
            [s lsbgAlert:@"替换失败" msg:@"无法写入素材文件。"];
            return;
        }
        [LSBGBaseListController lsbgNotifyChanged];   // 路径可能变了，立即生效
        [s lsbgReload];
        [s lsbgAlert:@"已替换" msg:@"素材文件已替换，名字保持不变。"];
    });
}

- (void)lsbgDeleteItem:(NSDictionary *)it {
    NSMutableArray *usedBy = [NSMutableArray array];
    for (NSString *loc in @[LSBG_LOC_MSG, LSBG_LOC_OPT, LSBG_LOC_CLR, LSBG_LOC_LOCK, LSBG_LOC_HOME, LSBG_LOC_CC]) {
        NSString *cur = LSBGLocationCurrentPath(loc);
        if ([cur isKindOfClass:[NSString class]] && [cur isEqualToString:it[@"path"]]) [usedBy addObject:LSBGLocationName(loc)];
    }
    NSString *msg = [NSString stringWithFormat:@"确定删除「%@」吗？文件会一起删掉。%@",
                     it[@"name"] ?: @"", usedBy.count ? [NSString stringWithFormat:@"\n它正用于：%@，删了那处背景会暂时空出来。", [usedBy componentsJoinedByString:@"、"]] : @""];
    UIAlertController *c = [UIAlertController alertControllerWithTitle:@"删除素材" message:msg preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) w = self;
    [c addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [c addAction:[UIAlertAction actionWithTitle:@"删除" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        __strong typeof(w) s = w;
        if (!s) return;
        LSBGLibraryDelete(it[@"id"]);
        [LSBGBaseListController lsbgNotifyChanged];
        [s lsbgReload];
        LSBGToastShow(@"已删除");
    }]];
    [self presentViewController:c animated:YES completion:nil];
}

@end
