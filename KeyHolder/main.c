// SpaceWalk's key holder: a small service inside the app that owns the saved API keys.
//
// macOS ties a Keychain entry to the exact program that made it, so an app that owned its keys itself would
// have to ask for the Mac password after every update. This program is the same, byte for byte, in every
// version, so the entry stays its own and nobody is asked.
//
// It stores with each key who saved it (the caller's code signing requirement) and gives the key back only to
// a caller that meets it. The caller is identified by the message itself, not by a process number.
// Do not change this file lightly: a changed key holder cannot read what the old one saved. See docs/SIGNING.md.
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <stdlib.h>
#include <string.h>
#include <xpc/xpc.h>

static CFStringRef text(const char *s) { return CFStringCreateWithCString(NULL, s, kCFStringEncodingUTF8); }

static CFMutableDictionaryRef query(const char *service, const char *account) {
    CFMutableDictionaryRef q = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFStringRef s = text(service), a = text(account);
    CFDictionarySetValue(q, kSecClass, kSecClassGenericPassword);
    CFDictionarySetValue(q, kSecAttrService, s);
    CFDictionarySetValue(q, kSecAttrAccount, a);
    CFRelease(s); CFRelease(a);
    return q;
}

// The caller's own signing requirement, as text. NULL if its signature is broken or missing.
static CFStringRef identity(SecCodeRef code) {
    SecStaticCodeRef still = NULL; SecRequirementRef r = NULL; CFStringRef out = NULL;
    if (SecCodeCheckValidity(code, kSecCSDefaultFlags, NULL) == errSecSuccess && SecCodeCopyStaticCode(code, kSecCSDefaultFlags, &still) == errSecSuccess
        && SecCodeCopyDesignatedRequirement(still, kSecCSDefaultFlags, &r) == errSecSuccess) SecRequirementCopyString(r, kSecCSDefaultFlags, &out);
    if (r) CFRelease(r);
    if (still) CFRelease(still);
    return out;
}
static bool meets(SecCodeRef code, CFStringRef requirement) {
    SecRequirementRef r = NULL;
    if (SecRequirementCreateWithString(requirement, kSecCSDefaultFlags, &r) != errSecSuccess) return false;
    bool ok = SecCodeCheckValidity(code, kSecCSDefaultFlags, r) == errSecSuccess;
    CFRelease(r);
    return ok;
}

// "ok", "none" (nothing saved), "other" (saved by a differently signed copy) or "failed".
static const char *look(CFMutableDictionaryRef q, SecCodeRef code, xpc_object_t reply, bool give) {
    CFDictionarySetValue(q, kSecReturnData, kCFBooleanTrue);
    CFTypeRef d = NULL;
    OSStatus s = SecItemCopyMatching(q, &d);
    CFDictionaryRemoveValue(q, kSecReturnData);
    if (s == errSecItemNotFound) return "none";
    if (s != errSecSuccess || !d) return "failed";
    const char *answer = "failed";
    CFPropertyListRef p = CFPropertyListCreateWithData(NULL, d, kCFPropertyListImmutable, NULL, NULL);
    if (p && CFGetTypeID(p) == CFDictionaryGetTypeID()) {
        CFStringRef who = CFDictionaryGetValue(p, CFSTR("who")); CFDataRef key = CFDictionaryGetValue(p, CFSTR("key"));
        if (who && key && CFGetTypeID(who) == CFStringGetTypeID() && CFGetTypeID(key) == CFDataGetTypeID()) {
            if (!meets(code, who)) answer = "other";
            else { answer = "ok"; if (give) xpc_dictionary_set_data(reply, "key", CFDataGetBytePtr(key), (size_t)CFDataGetLength(key)); }
        }
    }
    if (p) CFRelease(p);
    CFRelease(d);
    return answer;
}

static const char *save(CFMutableDictionaryRef q, SecCodeRef code, const void *key, size_t n) {
    CFStringRef who = identity(code);
    if (!who) return "failed";
    CFDataRef k = CFDataCreate(NULL, key, (CFIndex)n);
    const void *names[] = {CFSTR("who"), CFSTR("key")}, *values[] = {who, k};
    CFDictionaryRef p = CFDictionaryCreate(NULL, names, values, 2, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFDataRef d = CFPropertyListCreateData(NULL, p, kCFPropertyListBinaryFormat_v1_0, 0, NULL);
    SecItemDelete(q);
    CFDictionarySetValue(q, kSecValueData, d);
    OSStatus s = SecItemAdd(q, NULL);
    CFRelease(d); CFRelease(p); CFRelease(k); CFRelease(who);
    return s == errSecSuccess ? "ok" : "failed";
}

static void answer(xpc_connection_t peer, xpc_object_t m) {
    xpc_object_t reply = xpc_dictionary_create_reply(m);
    if (!reply) return;
    const char *op = xpc_dictionary_get_string(m, "op"), *service = xpc_dictionary_get_string(m, "service"), *account = xpc_dictionary_get_string(m, "account"), *r = "failed";
    SecCodeRef code = NULL;
    if (op && service && account && SecCodeCreateWithXPCMessage(m, kSecCSDefaultFlags, &code) == errSecSuccess) {
        CFMutableDictionaryRef q = query(service, account);
        if (!strcmp(op, "read")) r = look(q, code, reply, true);
        else if (!strcmp(op, "has")) r = look(q, code, reply, false);
        else if (!strcmp(op, "delete")) { OSStatus s = SecItemDelete(q); r = s == errSecSuccess || s == errSecItemNotFound ? "ok" : "failed"; }
        else if (!strcmp(op, "save")) { size_t n = 0; const void *k = xpc_dictionary_get_data(m, "key", &n); if (k && n && n < 65536) r = save(q, code, k, n); }
        CFRelease(q);
    }
    if (code) CFRelease(code);
    xpc_dictionary_set_string(reply, "result", r);
    xpc_connection_send_message(peer, reply);
    xpc_release(reply);
}

static void accept_peer(xpc_connection_t peer) {
    xpc_connection_set_event_handler(peer, ^(xpc_object_t m) { if (xpc_get_type(m) == XPC_TYPE_DICTIONARY) answer(peer, m); });
    xpc_connection_resume(peer);
}

int main(void) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    SecKeychainSetUserInteractionAllowed(false);     // never a password window
#pragma clang diagnostic pop
    xpc_main(accept_peer);
}
