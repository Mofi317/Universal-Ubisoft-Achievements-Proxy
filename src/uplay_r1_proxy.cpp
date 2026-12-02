static const char* kProtocolName = "R1";
static const int kProtocolId = 1;
#ifdef _WIN64
static const char* kDefaultOrigDll = "uplay_r1_orig64.dll";
#else
static const char* kDefaultOrigDll = "uplay_r1_orig32.dll";
#endif

#include "uplay_ach_common.h"

typedef int(__cdecl* FnEarnAchievement)(unsigned int, void*);
typedef int(__cdecl* FnAchWrite)(unsigned int);
typedef int(__cdecl* FnSetActionsCompleted)(const char**, unsigned int, void*);

extern "C" {

__declspec(dllexport) int __cdecl UPLAY_ACH_EarnAchievement(unsigned int aAchievementId, void* aOverlapped) {
    HMODULE orig = nullptr;
    {
        std::lock_guard<std::mutex> lock(g_mtx);
        InitProxyLocked();
        RecordAchievementLocked(aAchievementId, "UPLAY_ACH_EarnAchievement");
        orig = g_hOrig;
    }
    if (orig) {
        auto fn = reinterpret_cast<FnEarnAchievement>(GetProcAddress(orig, "UPLAY_ACH_EarnAchievement"));
        if (fn) return fn(aAchievementId, aOverlapped);
    }
    return 1;
}

__declspec(dllexport) int __cdecl UPLAY_ACH_Write(unsigned int aAchievementId) {
    HMODULE orig = nullptr;
    {
        std::lock_guard<std::mutex> lock(g_mtx);
        InitProxyLocked();
        RecordAchievementLocked(aAchievementId, "UPLAY_ACH_Write");
        orig = g_hOrig;
    }
    if (orig) {
        auto fn = reinterpret_cast<FnAchWrite>(GetProcAddress(orig, "UPLAY_ACH_Write"));
        if (fn) return fn(aAchievementId);
    }
    return 1;
}

__declspec(dllexport) int __cdecl UPLAY_WIN_SetActionsCompleted(const char** aActionIdsUtf8, unsigned int aActionIdsCount, void* aOverlapped) {
    HMODULE orig = nullptr;
    {
        std::lock_guard<std::mutex> lock(g_mtx);
        InitProxyLocked();

        if (aActionIdsUtf8 && aActionIdsCount > 0) {
            std::string joined;
            for (unsigned int i = 0; i < aActionIdsCount; ++i) {
                if (i > 0) joined += ", ";
                std::string act = aActionIdsUtf8[i] ? aActionIdsUtf8[i] : "(null)";
                joined += act;
                auto it = g_actionMap.find(act);
                if (it != g_actionMap.end()) {
                    WriteLog("ActionMap match: " + act + " -> " + it->second);
                    WriteAchievementTargetsLocked(it->second);
                }
            }
            WriteLog("UPLAY_WIN_SetActionsCompleted -> " + joined);
        }
        orig = g_hOrig;
    }
    if (orig) {
        auto fn = reinterpret_cast<FnSetActionsCompleted>(GetProcAddress(orig, "UPLAY_WIN_SetActionsCompleted"));
        if (fn) return fn(aActionIdsUtf8, aActionIdsCount, aOverlapped);
    }
    return 1;
}

} // extern "C"
