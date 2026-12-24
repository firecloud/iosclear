//
//  TSSilkDecoder.h
//  TrollCleaner
//
//  将微信 / QQ 专有 SILK v3 语音文件 (.silk / .slk / .aud / 无后缀) 离线解码为标准 PCM WAV 音频
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface TSSilkDecoder : NSObject

/// 检测文件是否为腾讯/Skype SILK v3 语音格式
+ (BOOL)isSilkFileAtPath:(NSString *)inputPath;

/// 将 SILK v3 文件解码并写入标准 24kHz 单声道 16-bit PCM WAV 文件
/// 成功返回 YES，失败返回 NO 并填充 error
+ (BOOL)decodeSilkFileAtPath:(NSString *)inputPath
                 toWavAtPath:(NSString *)outputWavPath
                       error:(NSError * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END
