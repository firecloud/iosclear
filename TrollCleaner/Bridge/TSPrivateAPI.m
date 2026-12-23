//
//  TSPrivateAPI.m
//  TrollCleaner
//
//  全部私有 API 均采用运行时动态调用（NSClassFromString / NSSelectorFromString），
//  确保在标准 iOS SDK 下零编译报错、零链接依赖，并在 iOS 15+ TrollStore 上稳定工作。
//

#import "TSPrivateAPI.h"
#import <objc/runtime.h>
#import <objc/message.h>

@implementation TSInstalledAppRecord
@end

@implementation TSPrivateAPI

+ (BOOL)hasUnsandboxedContainerAccess {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *path = @"/var/mobile/Containers/Data/Application";
    NSError *error = nil;
    NSArray *items = [fm contentsOfDirectoryAtPath:path error:&error];
    return (error == nil && items.count > 0);
}

+ (nullable id)safePerformSelector:(SEL)selector onTarget:(id)target {
    if (!target || ![target respondsToSelector:selector]) {
        return nil;
    }
    id (*func)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    return func(target, selector);
}

+ (NSArray<TSInstalledAppRecord *> *)fetchInstalledApplications {
    NSMutableArray<TSInstalledAppRecord *> *results = [NSMutableArray array];

    Class workspaceClass = NSClassFromString(@"LSApplicationWorkspace");
    if (!workspaceClass) {
        return results;
    }

    SEL defaultSel = NSSelectorFromString(@"defaultWorkspace");
    id workspace = [self safePerformSelector:defaultSel onTarget:workspaceClass];
    if (!workspace) {
        return results;
    }

    // 优先使用 allInstalledApplications，兜底 allApplications
    SEL listSel = NSSelectorFromString(@"allInstalledApplications");
    NSArray *proxies = [self safePerformSelector:listSel onTarget:workspace];
    if (![proxies isKindOfClass:[NSArray class]] || proxies.count == 0) {
        SEL fallbackSel = NSSelectorFromString(@"allApplications");
        proxies = [self safePerformSelector:fallbackSel onTarget:workspace];
    }

    if (![proxies isKindOfClass:[NSArray class]]) {
        return results;
    }

    SEL bundleIdSel = NSSelectorFromString(@"bundleIdentifier");
    SEL localizedNameSel = NSSelectorFromString(@"localizedName");
    SEL appTypeSel = NSSelectorFromString(@"applicationType");
    SEL shortVerSel = NSSelectorFromString(@"shortVersionString");
    SEL dataURLSel = NSSelectorFromString(@"dataContainerURL");
    SEL bundleURLSel = NSSelectorFromString(@"bundleURL");
    SEL groupURLsSel = NSSelectorFromString(@"groupContainerURLs");

    for (id proxy in proxies) {
        @autoreleasepool {
            NSString *bundleId = [self safePerformSelector:bundleIdSel onTarget:proxy];
            if (![bundleId isKindOfClass:[NSString class]] || bundleId.length == 0) {
                continue;
            }

            TSInstalledAppRecord *record = [[TSInstalledAppRecord alloc] init];
            record.bundleIdentifier = bundleId;

            NSString *name = [self safePerformSelector:localizedNameSel onTarget:proxy];
            if ([name isKindOfClass:[NSString class]] && name.length > 0) {
                record.displayName = name;
            } else {
                record.displayName = bundleId;
            }

            NSString *appType = [self safePerformSelector:appTypeSel onTarget:proxy];
            record.applicationType = [appType isKindOfClass:[NSString class]] ? appType : @"Unknown";

            NSString *shortVer = [self safePerformSelector:shortVerSel onTarget:proxy];
            if ([shortVer isKindOfClass:[NSString class]]) {
                record.shortVersion = shortVer;
            }

            NSURL *dataURL = [self safePerformSelector:dataURLSel onTarget:proxy];
            if ([dataURL isKindOfClass:[NSURL class]] && dataURL.path.length > 0) {
                record.dataContainerPath = dataURL.path;
            }

            NSURL *bundleURL = [self safePerformSelector:bundleURLSel onTarget:proxy];
            if ([bundleURL isKindOfClass:[NSURL class]] && bundleURL.path.length > 0) {
                record.bundlePath = bundleURL.path;
            }

            // 读取 App Group 共享容器映射（QQ、微信等大量扩展缓存保存在 App Group 中）
            NSMutableDictionary<NSString *, NSString *> *groups = [NSMutableDictionary dictionary];
            NSDictionary *rawGroups = [self safePerformSelector:groupURLsSel onTarget:proxy];
            if ([rawGroups isKindOfClass:[NSDictionary class]]) {
                [rawGroups enumerateKeysAndObjectsUsingBlock:^(id key, id obj, BOOL *stop) {
                    if ([key isKindOfClass:[NSString class]] && [obj isKindOfClass:[NSURL class]]) {
                        NSString *groupPath = ((NSURL *)obj).path;
                        if (groupPath.length > 0) {
                            groups[key] = groupPath;
                        }
                    }
                }];
            }
            record.groupContainerPaths = [groups copy];

            [results addObject:record];
        }
    }

    return results;
}

+ (nullable UIImage *)iconImageForBundleIdentifier:(NSString *)bundleIdentifier {
    if (bundleIdentifier.length == 0) {
        return nil;
    }

    // 私有方法: +[UIImage _applicationIconImageForBundleIdentifier:format:scale:]
    SEL iconSel = NSSelectorFromString(@"_applicationIconImageForBundleIdentifier:format:scale:");
    if ([UIImage respondsToSelector:iconSel]) {
        typedef UIImage *(*IconFunc)(id, SEL, NSString *, int, CGFloat);
        IconFunc func = (IconFunc)objc_msgSend;
        CGFloat scale = [UIScreen mainScreen].scale;
        // format = 2 对应标准 60pt 桌面高清圆角图标
        UIImage *image = func([UIImage class], iconSel, bundleIdentifier, 2, scale);
        if ([image isKindOfClass:[UIImage class]]) {
            return image;
        }
    }
    return nil;
}

+ (nullable UIImage *)fallbackIconFromBundlePath:(NSString *)bundlePath {
    if (bundlePath.length == 0) {
        return nil;
    }
    NSString *infoPath = [bundlePath stringByAppendingPathComponent:@"Info.plist"];
    NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:infoPath];
    if (!info) {
        return nil;
    }

    NSArray<NSString *> *iconFiles = info[@"CFBundleIcons"][@"CFBundlePrimaryIcon"][@"CFBundleIconFiles"];
    if (![iconFiles isKindOfClass:[NSArray class]] || iconFiles.count == 0) {
        return nil;
    }

    NSString *lastIconName = iconFiles.lastObject;
    NSArray<NSString *> *candidates = @[
        [lastIconName stringByAppendingString:@"@3x.png"],
        [lastIconName stringByAppendingString:@"@2x.png"],
        [lastIconName stringByAppendingString:@".png"],
        lastIconName
    ];

    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *candidate in candidates) {
        NSString *fullPath = [bundlePath stringByAppendingPathComponent:candidate];
        if ([fm fileExistsAtPath:fullPath]) {
            UIImage *img = [UIImage imageWithContentsOfFile:fullPath];
            if (img) {
                return img;
            }
        }
    }
    return nil;
}

@end
