//
//  TSSilkDecoder.m
//  TrollCleaner
//
//  基于开源 SILK v3 SDK (SKP_Silk_SDK_API) 实现微信/QQ 历史语音纯离线解码为标准 WAV。
//  同时兼容带 0x02 腾讯前导字节的微信 .aud/.silk 与标准 #!SILK_V3 头部。
//

#import "TSSilkDecoder.h"
#import "SKP_Silk_SDK_API.h"
#import <stdint.h>

static void writeLittleEndianUInt32(uint8_t *buf, uint32_t v) {
    buf[0] = (uint8_t)(v & 0xFF);
    buf[1] = (uint8_t)((v >> 8) & 0xFF);
    buf[2] = (uint8_t)((v >> 16) & 0xFF);
    buf[3] = (uint8_t)((v >> 24) & 0xFF);
}

static void writeLittleEndianUInt16(uint8_t *buf, uint16_t v) {
    buf[0] = (uint8_t)(v & 0xFF);
    buf[1] = (uint8_t)((v >> 8) & 0xFF);
}

@implementation TSSilkDecoder

+ (BOOL)isSilkFileAtPath:(NSString *)inputPath {
    NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:inputPath];
    if (!fh) return NO;
    NSData *header = [fh readDataOfLength:12];
    [fh closeFile];
    if (header.length < 9) return NO;

    const uint8_t *b = (const uint8_t *)header.bytes;
    if (b[0] == 0x02 && header.length >= 10 && memcmp(b + 1, "#!SILK_V3", 9) == 0) {
        return YES;
    }
    if (memcmp(b, "#!SILK_V3", 9) == 0) {
        return YES;
    }
    return NO;
}

+ (BOOL)decodeSilkFileAtPath:(NSString *)inputPath
                 toWavAtPath:(NSString *)outputWavPath
                       error:(NSError * _Nullable * _Nullable)error {
    NSData *data = [NSData dataWithContentsOfFile:inputPath options:0 error:error];
    if (!data || data.length < 12) {
        if (error && !*error) {
            *error = [NSError errorWithDomain:@"TSSilkDecoder" code:1 userInfo:@{NSLocalizedDescriptionKey: @"语音文件为空或读取失败"}];
        }
        return NO;
    }

    const uint8_t *bytes = (const uint8_t *)data.bytes;
    NSUInteger length = data.length;
    NSUInteger offset = 0;

    // 兼容微信/QQ 的 0x02 前缀 + #!SILK_V3 头
    if (bytes[0] == 0x02 && length >= 10 && memcmp(bytes + 1, "#!SILK_V3", 9) == 0) {
        offset = 10;
    } else if (memcmp(bytes, "#!SILK_V3", 9) == 0) {
        offset = 9;
    } else {
        if (error) {
            *error = [NSError errorWithDomain:@"TSSilkDecoder" code:2 userInfo:@{NSLocalizedDescriptionKey: @"不是有效的 SILK v3 语音文件"}];
        }
        return NO;
    }

    SKP_int32 decSizeBytes = 0;
    if (SKP_Silk_SDK_Get_Decoder_Size(&decSizeBytes) != 0 || decSizeBytes <= 0) {
        if (error) {
            *error = [NSError errorWithDomain:@"TSSilkDecoder" code:3 userInfo:@{NSLocalizedDescriptionKey: @"初始化 SILK 解码器状态大小失败"}];
        }
        return NO;
    }

    void *decState = calloc(1, (size_t)decSizeBytes);
    if (!decState) {
        if (error) {
            *error = [NSError errorWithDomain:@"TSSilkDecoder" code:4 userInfo:@{NSLocalizedDescriptionKey: @"内存分配失败"}];
        }
        return NO;
    }

    if (SKP_Silk_SDK_InitDecoder(decState) != 0) {
        free(decState);
        if (error) {
            *error = [NSError errorWithDomain:@"TSSilkDecoder" code:5 userInfo:@{NSLocalizedDescriptionKey: @"SILK 解码器初始化失败"}];
        }
        return NO;
    }

    const int32_t sampleRate = 24000;
    SKP_SILK_SDK_DecControlStruct decControl;
    memset(&decControl, 0, sizeof(decControl));
    decControl.API_sampleRate = sampleRate;

    NSMutableData *pcmData = [NSMutableData dataWithCapacity:length * 16];
    // 44 字节标准 WAV 头部占位
    uint8_t wavHeader[44] = {0};
    [pcmData appendBytes:wavHeader length:44];

    // 每帧最多 20ms * 5 子帧 @ 24kHz = 2400 samples
    const int maxFrameSamples = (sampleRate / 1000) * 20 * 5;
    SKP_int16 *outBuf = (SKP_int16 *)malloc((size_t)maxFrameSamples * sizeof(SKP_int16));
    if (!outBuf) {
        free(decState);
        return NO;
    }

    while (offset + 2 <= length) {
        // 读取 2 字节小端帧长度
        int16_t nBytes = (int16_t)(bytes[offset] | (bytes[offset + 1] << 8));
        offset += 2;
        if (nBytes <= 0) {
            // 微信/QQ 结尾常见 0xFFFF (-1) 终止标记
            break;
        }
        if (offset + (NSUInteger)nBytes > length) {
            break;
        }

        const SKP_uint8 *framePtr = bytes + offset;
        offset += (NSUInteger)nBytes;

        int frames = 0;
        do {
            SKP_int16 len = 0;
            SKP_int ret = SKP_Silk_SDK_Decode(decState, &decControl, 0, framePtr, nBytes, outBuf, &len);
            if (ret != 0) {
                break;
            }
            if (len > 0) {
                [pcmData appendBytes:outBuf length:(NSUInteger)len * sizeof(SKP_int16)];
            }
            frames++;
        } while (decControl.moreInternalDecoderFrames && frames < 10);
    }

    free(outBuf);
    free(decState);

    if (pcmData.length <= 44) {
        if (error) {
            *error = [NSError errorWithDomain:@"TSSilkDecoder" code:6 userInfo:@{NSLocalizedDescriptionKey: @"语音文件未解出有效音频帧"}];
        }
        return NO;
    }

    // 回填标准 RIFF WAVE 头部
    uint32_t dataBytes = (uint32_t)(pcmData.length - 44);
    uint8_t *hdr = (uint8_t *)pcmData.mutableBytes;
    memcpy(hdr + 0, "RIFF", 4);
    writeLittleEndianUInt32(hdr + 4, 36 + dataBytes);
    memcpy(hdr + 8, "WAVE", 4);
    memcpy(hdr + 12, "fmt ", 4);
    writeLittleEndianUInt32(hdr + 16, 16);             // PCM chunk size
    writeLittleEndianUInt16(hdr + 20, 1);              // PCM format
    writeLittleEndianUInt16(hdr + 22, 1);              // Mono
    writeLittleEndianUInt32(hdr + 24, (uint32_t)sampleRate);
    writeLittleEndianUInt32(hdr + 28, (uint32_t)(sampleRate * 2));
    writeLittleEndianUInt16(hdr + 32, 2);              // BlockAlign
    writeLittleEndianUInt16(hdr + 34, 16);             // BitsPerSample
    memcpy(hdr + 36, "data", 4);
    writeLittleEndianUInt32(hdr + 40, dataBytes);

    return [pcmData writeToFile:outputWavPath options:NSDataWritingAtomic error:error];
}

@end
