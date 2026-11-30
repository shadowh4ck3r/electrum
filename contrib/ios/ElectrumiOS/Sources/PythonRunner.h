#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Boots the embedded CPython (BeeWare Python-Apple-support) and runs the
/// Electrum daemon via electrum.gui.ios_bridge.server.main(). Blocks until the
/// daemon exits, so call it from a background thread.
@interface PythonRunner : NSObject
+ (int)runDaemonWithDataDir:(NSString *)dataDir
                 pythonHome:(NSString *)pythonHome
                 modulePaths:(NSArray<NSString *> *)modulePaths;
@end

NS_ASSUME_NONNULL_END
