# JNI resolves this class and these method names directly.
-keep class com.glitch_vpn.core.GlitchVpnService {
    private native java.lang.String nativeEngineTraffic();
    private native void nativeEngineUnderlyingNetwork(int, long, int, int);
    private native boolean nativeBindSessionGuard();
    public static native void nativeSendEventsTo(long);
    private static native void nativeStopSession(long);
    public static boolean confirmSessionGuard(java.lang.String);
    public static void finishSessionGuard(java.lang.String);
    public static void sessionOver(long);
}
