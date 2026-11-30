#import "PythonRunner.h"
#include <Python/Python.h>

@implementation PythonRunner

+ (int)runDaemonWithDataDir:(NSString *)dataDir
                 pythonHome:(NSString *)pythonHome
                modulePaths:(NSArray<NSString *> *)modulePaths {
    PyStatus status;
    PyPreConfig preconfig;
    PyPreConfig_InitIsolatedConfig(&preconfig);
    preconfig.utf8_mode = 1;
    status = Py_PreInitialize(&preconfig);
    if (PyStatus_Exception(status)) { return 10; }

    PyConfig config;
    PyConfig_InitIsolatedConfig(&config);
    config.buffered_stdio = 0;
    config.write_bytecode = 0;
    config.install_signal_handlers = 0;

    status = PyConfig_SetBytesString(&config, &config.home, pythonHome.UTF8String);
    if (PyStatus_Exception(status)) { PyConfig_Clear(&config); return 11; }

    config.module_search_paths_set = 1;
    for (NSString *p in modulePaths) {
        wchar_t *w = Py_DecodeLocale(p.UTF8String, NULL);
        status = PyWideStringList_Append(&config.module_search_paths, w);
        PyMem_RawFree(w);
        if (PyStatus_Exception(status)) { PyConfig_Clear(&config); return 12; }
    }

    status = Py_InitializeFromConfig(&config);
    PyConfig_Clear(&config);
    if (PyStatus_Exception(status)) { return 13; }

    int rc = 0;
    PyObject *mod = PyImport_ImportModule("electrum.gui.ios_bridge.server");
    if (mod == NULL) {
        PyErr_Print();
        rc = 14;
    } else {
        PyObject *res = PyObject_CallMethod(mod, "main", "s", dataDir.UTF8String);
        if (res == NULL) { PyErr_Print(); rc = 15; }
        Py_XDECREF(res);
        Py_DECREF(mod);
    }
    Py_Finalize();
    return rc;
}

@end
