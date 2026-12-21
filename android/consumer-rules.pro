-keep class com.glitch_vpn.core.GlitchVpnService {
    private native boolean nativeBindSessionGuard();
    public static boolean confirmSessionGuard(java.lang.String);
    public static void finishSessionGuard(java.lang.String);
}
