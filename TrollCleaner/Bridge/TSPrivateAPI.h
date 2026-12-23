//
//  TSPrivateAPI.h
//  TrollCleaner
//
//  封装 iOS 15+ TrollStore 环境下读取已安装 App 列表、容器路径与图标的私有 API 调用
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// 从 LaunchServices 读取到的应用原始记录
@interface TSInstalledAppRecord : NSObject

@property (nonatomic, copy) NSString *bundleIdentifier;
@property (nonatomic, copy) NSString *displayName;
@property (nonatomic, copy) NSString *applicationType; // "User" / "System"
@property (nonatomic, copy, nullable) NSString *shortVersion;
@property (nonatomic, copy, nullable) NSString *dataContainerPath;
@property (nonatomic, copy, nullable) NSString *bundlePath;
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *groupContainerPaths;

@end

/// TrollStore 私有 API 安全桥接工具类
@interface TSPrivateAPI : NSObject

/// 检测当前进程是否拥有 TrollStore 无沙盒读取全容器权限
+ (BOOL)hasUnsandboxedContainerAccess;

/// 通过 LSApplicationWorkspace 获取全部已安装应用（仅返回存在数据容器或应用包的有效条目）
+ (NSArray<TSInstalledAppRecord *> *)fetchInstalledApplications;

/// 通过 UIImage 私有方法获取指定 BundleID 的高清桌面图标
+ (nullable UIImage *)iconImageForBundleIdentifier:(NSString *)bundleIdentifier;

/// 从 App Bundle 目录兜底解析图标文件
+ (nullable UIImage *)fallbackIconFromBundlePath:(NSString *)bundlePath;

@end

NS_ASSUME_NONNULL_END
