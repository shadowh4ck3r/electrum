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

    // Run through a tiny bootstrap so any Python traceback is written to
    // <dataDir>/startup_error.log, which the Swift UI shows if the core fails to start.
    static const char *bootstrap =
        "import sys, os, traceback\n"
        "def _ios_run(data_dir):\n"
        "    try:\n"
        "        import importlib.util\n"
        "        for p in sys.path:\n"
        "            f = os.path.join(p, 'electrum', 'gui', 'ios_bridge', 'bootstrap.py')\n"
        "            if os.path.isfile(f):\n"
        "                spec = importlib.util.spec_from_file_location('ios_bootstrap', f)\n"
        "                m = importlib.util.module_from_spec(spec)\n"
        "                sys.modules['ios_bootstrap'] = m\n"
        "                spec.loader.exec_module(m)\n"
        "                m.run(data_dir)\n"
        "                return\n"
        "        raise RuntimeError('electrum/gui/ios_bridge/bootstrap.py is missing from the app bundle')\n"
        "    except BaseException:\n"
        "        with open(data_dir + '/startup_error.log', 'w') as f:\n"
        "            f.write('Python ' + sys.version + '\\n')\n"
        "            traceback.print_exc(file=f)\n"
        "        raise\n";
    int rc = 0;
    PyObject *globals = PyModule_GetDict(PyImport_AddModule("__main__"));
    PyObject *def = PyRun_String(bootstrap, Py_file_input, globals, globals);
    if (def == NULL) {
        PyErr_Print();
        rc = 14;
    } else {
        Py_DECREF(def);
        PyObject *fn = PyDict_GetItemString(globals, "_ios_run");  // borrowed
        PyObject *res = fn ? PyObject_CallFunction(fn, "s", dataDir.UTF8String) : NULL;
        if (res == NULL) { PyErr_Print(); rc = 15; }
        Py_XDECREF(res);
    }
    Py_Finalize();
    return rc;
}

@end
