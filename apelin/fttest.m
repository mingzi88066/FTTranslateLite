// 设备端自测：用 tweak 同一套 FTConfig + FTTranslator 跑一次真实翻译
// 编译：见 apelin/build.sh 里的注释，或
//   clang -arch arm64e -fobjc-arc -I. -framework Foundation FTConfig.m FTTranslator.m fttest.m -o fttest
#import <Foundation/Foundation.h>
#import "FTConfig.h"
#import "FTTranslator.h"

int main(void) {
    @autoreleasepool {
        NSLog(@"FTTEST prefsPath=%@ states=%lu id=%@ key=%@ service=%@ lang=%@",
              [FTConfig prefsFilePath],
              (unsigned long)[FTConfig appStates].count,
              [FTConfig baiduAppId],
              [FTConfig baiduKey].length ? @"(set)" : @"(empty)",
              [FTConfig service],
              [FTConfig targetLanguage]);

        __block BOOL done = NO;
        [FTTranslator translate:@"Hello world" completion:^(NSString *translated, NSError *error) {
            NSLog(@"FTTEST result=%@ error=%@", translated ?: @"(nil)", error.localizedDescription ?: @"(none)");
            done = YES;
        }];
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:20];
        while (!done && [deadline timeIntervalSinceNow] > 0) {
            [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                     beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
        }
        return done ? 0 : 1;
    }
}
