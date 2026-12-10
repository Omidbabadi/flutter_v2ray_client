package dev.amirzr.flutter_v2ray_client.v2ray.utils;

import android.content.Context;
import android.content.res.AssetFileDescriptor;
import android.util.Log;

import dev.amirzr.flutter_v2ray_client.v2ray.core.V2rayCoreManager;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashSet;
import java.util.Locale;
import java.util.Set;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

public class Utilities {

    private static final int COPY_BUFFER_SIZE = 65536; // 64 KB
    private static final Set<String> GEO_ASSET_FILES = new HashSet<>(
            Arrays.asList("geoip.dat", "geosite.dat"));
    private static final Set<String> IGNORED_OUTBOUND_TAGS = new HashSet<>(
            Arrays.asList("direct", "blackhole", "dns-out", "dns", "metrics_out", "api"));
    private static final ExecutorService ASSET_COPY_EXECUTOR = Executors.newSingleThreadExecutor();

    public static void CopyFiles(InputStream src, File dst) throws IOException {
        try (OutputStream out = new FileOutputStream(dst)) {
            byte[] buf = new byte[COPY_BUFFER_SIZE];
            int len;
            while ((len = src.read(buf)) > 0) {
                out.write(buf, 0, len);
            }
        }
    }

    public static String getUserAssetsPath(Context context) {
        File extDir = context.getExternalFilesDir("assets");
        if (extDir == null) {
            return context.getDir("assets", 0).getAbsolutePath();
        }
        if (!extDir.exists() && !extDir.mkdirs()) {
            return context.getDir("assets", 0).getAbsolutePath();
        }
        return extDir.getAbsolutePath();
    }

    public static void copyAssets(final Context context) {
        if (context == null) {
            return;
        }
        final Context appContext = context.getApplicationContext();
        ASSET_COPY_EXECUTOR.execute(() -> copyAssetsSync(appContext));
    }

    private static void copyAssetsSync(final Context context) {
        String extFolder = getUserAssetsPath(context);
        if (extFolder == null || extFolder.isEmpty()) {
            return;
        }
        File outDir = new File(extFolder);
        if (!outDir.exists()) {
            //noinspection ResultOfMethodCallIgnored
            outDir.mkdirs();
        }
        try {
            String[] assetList = context.getAssets().list("");
            if (assetList == null) {
                return;
            }
            for (String assetName : assetList) {
                if (!GEO_ASSET_FILES.contains(assetName)) {
                    continue;
                }
                File dst = new File(outDir, assetName);
                long expectedSize = -1L;
                try (AssetFileDescriptor afd = context.getAssets().openFd(assetName)) {
                    expectedSize = afd.getLength();
                } catch (IOException ignored) {
                    // Asset may be compressed inside the APK; fall back to stream check below.
                }
                if (expectedSize > 0 && dst.exists() && dst.length() == expectedSize) {
                    continue;
                }
                try (InputStream in = context.getAssets().open(assetName)) {
                    if (expectedSize <= 0) {
                        long available = in.available();
                        if (available > 0 && dst.exists() && dst.length() == available) {
                            continue;
                        }
                    }
                    File tmp = new File(outDir, assetName + ".tmp");
                    CopyFiles(in, tmp);
                    if (!tmp.renameTo(dst)) {
                        try (InputStream retryIn = context.getAssets().open(assetName)) {
                            CopyFiles(retryIn, dst);
                        }
                        //noinspection ResultOfMethodCallIgnored
                        tmp.delete();
                    }
                }
            }
        } catch (Exception e) {
            Log.e("Utilities", "copyAssets failed=>", e);
        }
    }

    public static String convertIntToTwoDigit(int value) {
        if (value < 10) return "0" + value;
        else return value + "";
    }

    /**
     * Sanitize JSON for current Xray core before load/measure:
     * - strip removed {@code allowInsecure}
     * - migrate freedom {@code settings.domainStrategy} -> {@code streamSettings.sockopt.domainStrategy}
     */
    public static String stripRemovedTlsOptions(String config) {
        if (config == null || config.isEmpty()) {
            return config;
        }
        try {
            JSONObject json = new JSONObject(config);
            stripAllowInsecureRecursive(json);
            migrateFreedomDomainStrategy(json);
            return json.toString();
        } catch (Exception e) {
            return config;
        }
    }

    private static void stripAllowInsecureRecursive(Object node) {
        if (node instanceof JSONObject) {
            JSONObject obj = (JSONObject) node;
            obj.remove("allowInsecure");
            JSONArray names = obj.names();
            if (names == null) {
                return;
            }
            for (int i = 0; i < names.length(); i++) {
                try {
                    stripAllowInsecureRecursive(obj.get(names.getString(i)));
                } catch (Exception ignored) {
                }
            }
        } else if (node instanceof JSONArray) {
            JSONArray arr = (JSONArray) node;
            for (int i = 0; i < arr.length(); i++) {
                try {
                    stripAllowInsecureRecursive(arr.get(i));
                } catch (Exception ignored) {
                }
            }
        }
    }

    private static void migrateFreedomDomainStrategy(JSONObject root) {
        if (!root.has("outbounds")) {
            return;
        }
        try {
            JSONArray outbounds = root.getJSONArray("outbounds");
            for (int i = 0; i < outbounds.length(); i++) {
                JSONObject outbound = outbounds.optJSONObject(i);
                if (outbound == null) {
                    continue;
                }
                if (!"freedom".equalsIgnoreCase(outbound.optString("protocol", ""))) {
                    continue;
                }
                JSONObject settings = outbound.optJSONObject("settings");
                if (settings == null || !settings.has("domainStrategy")) {
                    continue;
                }
                String strategy = settings.optString("domainStrategy", "");
                settings.remove("domainStrategy");
                if (strategy.isEmpty()) {
                    continue;
                }
                if ("UseIp".equalsIgnoreCase(strategy)) {
                    strategy = "UseIP";
                }
                JSONObject streamSettings = outbound.optJSONObject("streamSettings");
                if (streamSettings == null) {
                    streamSettings = new JSONObject();
                    outbound.put("streamSettings", streamSettings);
                }
                JSONObject sockopt = streamSettings.optJSONObject("sockopt");
                if (sockopt == null) {
                    sockopt = new JSONObject();
                    streamSettings.put("sockopt", sockopt);
                }
                if (!sockopt.has("domainStrategy")) {
                    sockopt.put("domainStrategy", strategy);
                }
            }
        } catch (Exception ignored) {
        }
    }

    public static V2rayConfig parseV2rayJsonFile(
            final String remark,
            String config,
            final ArrayList<String> blockedApplication,
            final ArrayList<String> bypass_subnets) {
        return parseV2rayJsonFile(remark, config, blockedApplication, null, true, bypass_subnets);
    }

    public static V2rayConfig parseV2rayJsonFile(
            final String remark,
            String config,
            final ArrayList<String> blockedApplication,
            final ArrayList<String> allowedApplications,
            final boolean excludeSelf,
            final ArrayList<String> bypass_subnets) {
        final V2rayConfig v2rayConfig = new V2rayConfig();
        v2rayConfig.REMARK = remark != null ? remark : "";
        v2rayConfig.BLOCKED_APPS = blockedApplication;
        v2rayConfig.ALLOWED_APPS = allowedApplications;
        v2rayConfig.EXCLUDE_SELF = excludeSelf;
        v2rayConfig.BYPASS_SUBNETS = bypass_subnets;
        v2rayConfig.APPLICATION_ICON = AppConfigs.APPLICATION_ICON;
        v2rayConfig.APPLICATION_NAME = AppConfigs.APPLICATION_NAME;
        v2rayConfig.NOTIFICATION_DISCONNECT_BUTTON_NAME = AppConfigs.NOTIFICATION_DISCONNECT_BUTTON_NAME;
        config = stripRemovedTlsOptions(config);
        try {
            JSONObject configJson = new JSONObject(config);
            extractLocalPorts(configJson, v2rayConfig);
            extractServerAddressAndPort(configJson, v2rayConfig);
            config = ensureStatsAndApi(configJson, config, v2rayConfig);
        } catch (Exception e) {
            Log.e(Utilities.class.getName(), "parseV2rayJsonFile failed => ", e);
            return null;
        }
        v2rayConfig.V2RAY_FULL_JSON_CONFIG = config;
        return v2rayConfig;
    }

    private static void extractLocalPorts(JSONObject configJson, V2rayConfig target) {
        JSONArray inbounds = configJson.optJSONArray("inbounds");
        if (inbounds == null) {
            Log.w(V2rayCoreManager.class.getSimpleName(),
                    "parseV2rayJsonFile warn => no inbounds array found; continuing.");
            return;
        }
        for (int i = 0; i < inbounds.length(); i++) {
            JSONObject inbound = inbounds.optJSONObject(i);
            if (inbound == null || !inbound.has("port")) {
                continue;
            }
            String proto = inbound.optString("protocol", "");
            if ("socks".equals(proto)) {
                target.LOCAL_SOCKS5_PORT = inbound.optInt("port", target.LOCAL_SOCKS5_PORT);
            } else if ("http".equals(proto)) {
                target.LOCAL_HTTP_PORT = inbound.optInt("port", target.LOCAL_HTTP_PORT);
            }
        }
    }

    private static String ensureStatsAndApi(
            JSONObject configJson,
            String fallbackConfig,
            V2rayConfig target) {
        try {
            if (configJson.has("policy")) {
                configJson.remove("policy");
            }
            if (configJson.has("stats")) {
                configJson.remove("stats");
            }
        } catch (Exception ignored) {
            // ignore
        }
        if (!AppConfigs.ENABLE_TRAFFIC_AND_SPEED_STATICS) {
            return fallbackConfig;
        }
        try {
            JSONObject policy = new JSONObject();
            JSONObject levels = new JSONObject();
            levels.put("8", new JSONObject()
                    .put("connIdle", 300)
                    .put("downlinkOnly", 1)
                    .put("handshake", 4)
                    .put("uplinkOnly", 1));
            JSONObject system = new JSONObject()
                    .put("statsOutboundUplink", true)
                    .put("statsOutboundDownlink", true);
            policy.put("levels", levels);
            policy.put("system", system);
            configJson.put("policy", policy);
            configJson.put("stats", new JSONObject());
            target.ENABLE_TRAFFIC_STATICS = true;
            return configJson.toString();
        } catch (Exception ignored) {
            return fallbackConfig;
        }
    }

    private static void extractServerAddressAndPort(JSONObject configJson, V2rayConfig target) {
        try {
            JSONArray outbounds = configJson.optJSONArray("outbounds");
            if (outbounds == null || outbounds.length() == 0) {
                return;
            }
            JSONObject firstOutbound = outbounds.optJSONObject(0);
            if (firstOutbound == null) {
                return;
            }
            JSONObject settings = firstOutbound.optJSONObject("settings");
            if (settings == null) {
                return;
            }

            JSONObject endpoint = null;
            JSONArray vnext = settings.optJSONArray("vnext");
            if (vnext != null && vnext.length() > 0) {
                endpoint = vnext.optJSONObject(0);
            }
            if (endpoint == null) {
                JSONArray servers = settings.optJSONArray("servers");
                if (servers != null && servers.length() > 0) {
                    endpoint = servers.optJSONObject(0);
                }
            }
            if (endpoint == null && settings.has("address")) {
                // Hysteria / Hysteria2 and other protocols with direct address/port on settings
                endpoint = settings;
            }
            if (endpoint != null) {
                String addr = endpoint.optString("address", "");
                if (!addr.isEmpty()) {
                    target.CONNECTED_V2RAY_SERVER_ADDRESS = addr;
                }
                if (endpoint.has("port") && !endpoint.isNull("port")) {
                    target.CONNECTED_V2RAY_SERVER_PORT = String.valueOf(endpoint.opt("port"));
                }
            }
        } catch (Exception e) {
            Log.w(Utilities.class.getName(),
                    "Could not extract server address/port from outbound[0], continuing", e);
        }
    }

    /**
     * Returns the tag of the primary proxied outbound, falling back to {@code "proxy"}.
     */
    public static String extractPrimaryOutboundTag(JSONObject root) {
        if (root == null) {
            return "proxy";
        }
        JSONArray outbounds = root.optJSONArray("outbounds");
        if (outbounds != null) {
            for (int i = 0; i < outbounds.length(); i++) {
                JSONObject outbound = outbounds.optJSONObject(i);
                if (outbound == null) {
                    continue;
                }
                String proto = outbound.optString("protocol", "").toLowerCase(Locale.US);
                String tag = outbound.optString("tag", "");
                if ("dns".equals(proto) || "blackhole".equals(proto) || "freedom".equals(proto)) {
                    continue;
                }
                if (!tag.isEmpty() && !IGNORED_OUTBOUND_TAGS.contains(tag.toLowerCase(Locale.US))) {
                    return tag;
                }
            }
        }
        return "proxy";
    }

    /**
     * Injects an Xray built-in TUN inbound so LibXrayLite can consume VpnService FD via
     * {@code startLoop(config, tunFd)}. Required for VPN mode with modern AndroidLibXrayLite.
     */
    public static String ensureTunInbound(String config, int mtu) {
        if (config == null || config.isEmpty()) {
            return config;
        }
        try {
            JSONObject json = new JSONObject(config);
            String tunTag = ensureTunInboundEntry(json, mtu);
            String dnsTag = ensureDnsConfig(json);
            String dnsOutboundTag = ensureDnsOutbound(json);
            String primaryOutboundTag = ensureProxyOutboundTag(json);
            ensureTunAndRoutingRules(json, tunTag, dnsTag, dnsOutboundTag, primaryOutboundTag);
            return json.toString();
        } catch (Exception e) {
            Log.e(Utilities.class.getName(), "ensureTunInbound failed", e);
            return config;
        }
    }

    private static String ensureTunInboundEntry(JSONObject json, int mtu) throws JSONException {
        JSONArray inbounds = json.optJSONArray("inbounds");
        if (inbounds == null) {
            inbounds = new JSONArray();
            json.put("inbounds", inbounds);
        }
        for (int i = 0; i < inbounds.length(); i++) {
            JSONObject inbound = inbounds.optJSONObject(i);
            if (inbound != null && "tun".equalsIgnoreCase(inbound.optString("protocol", ""))) {
                return configureExistingTunInbound(inbound, mtu);
            }
        }
        String tunTag = "tun";
        inbounds.put(createDefaultTunInbound(tunTag, mtu));
        return tunTag;
    }

    private static String configureExistingTunInbound(JSONObject inbound, int mtu) throws JSONException {
        String existingTag = inbound.optString("tag", "");
        String tunTag = existingTag.isEmpty() ? "tun" : existingTag;
        if (existingTag.isEmpty()) {
            inbound.put("tag", tunTag);
        }
        JSONObject settings = inbound.optJSONObject("settings");
        if (settings == null) {
            settings = new JSONObject();
            inbound.put("settings", settings);
        }
        settings.put("MTU", mtu);

        JSONObject sniffing = inbound.optJSONObject("sniffing");
        if (sniffing == null) {
            sniffing = new JSONObject();
            inbound.put("sniffing", sniffing);
        }
        sniffing.put("enabled", true);
        if (!sniffing.has("destOverride") || sniffing.isNull("destOverride")) {
            sniffing.put("destOverride", new JSONArray()
                    .put("http")
                    .put("tls")
                    .put("quic"));
        }
        return tunTag;
    }

    private static JSONObject createDefaultTunInbound(String tunTag, int mtu) throws JSONException {
        JSONObject tunInbound = new JSONObject();
        tunInbound.put("tag", tunTag);
        tunInbound.put("protocol", "tun");
        tunInbound.put("settings", new JSONObject()
                .put("name", "xray0")
                .put("MTU", mtu)
                .put("userLevel", 8));
        tunInbound.put("sniffing", new JSONObject()
                .put("enabled", true)
                .put("destOverride", new JSONArray()
                        .put("http")
                        .put("tls")
                        .put("quic")));
        return tunInbound;
    }

    private static String ensureDnsConfig(JSONObject json) throws JSONException {
        // Prefer IPv4 and keep DNS working under VPN.
        JSONObject dns = json.optJSONObject("dns");
        if (dns == null) {
            dns = new JSONObject();
            json.put("dns", dns);
        }
        // A config that ships its own DNS servers (fakedns, DoH, split DNS...)
        // keeps its own servers and queryStrategy instead of being overwritten.
        JSONArray existingServers = dns.optJSONArray("servers");
        final boolean userDefinedDns = existingServers != null && existingServers.length() > 0;
        if (!userDefinedDns) {
            if (!dns.has("queryStrategy") || dns.isNull("queryStrategy")) {
                dns.put("queryStrategy", "UseIPv4");
            }
            dns.put("servers", new JSONArray()
                    .put("1.1.1.1")
                    .put("8.8.8.8"));
        }
        if (!dns.has("tag") || dns.isNull("tag") || dns.optString("tag", "").isEmpty()) {
            dns.put("tag", "dns");
        }
        return dns.optString("tag", "dns");
    }

    private static String ensureDnsOutbound(JSONObject json) throws JSONException {
        JSONArray outbounds = json.optJSONArray("outbounds");
        if (outbounds == null) {
            outbounds = new JSONArray();
            json.put("outbounds", outbounds);
        }
        for (int i = 0; i < outbounds.length(); i++) {
            JSONObject outbound = outbounds.optJSONObject(i);
            if (outbound != null && "dns".equals(outbound.optString("protocol"))) {
                String existingDnsOutTag = outbound.optString("tag", "");
                return existingDnsOutTag.isEmpty() ? "dns-out" : existingDnsOutTag;
            }
        }
        outbounds.put(new JSONObject()
                .put("tag", "dns-out")
                .put("protocol", "dns"));
        return "dns-out";
    }

    private static String ensureProxyOutboundTag(JSONObject json) {
        return extractPrimaryOutboundTag(json);
    }

    private static void ensureTunAndRoutingRules(
            JSONObject json,
            String tunTag,
            String dnsTag,
            String dnsOutboundTag,
            String primaryOutboundTag) throws JSONException {
        JSONObject routing = json.optJSONObject("routing");
        if (routing == null) {
            routing = new JSONObject();
            json.put("routing", routing);
        }
        if (!routing.has("domainStrategy") || routing.isNull("domainStrategy")) {
            routing.put("domainStrategy", "AsIs");
        }
        JSONArray rules = routing.optJSONArray("rules");
        if (rules == null) {
            rules = new JSONArray();
            routing.put("rules", rules);
        }
        // DNS routing, modelled on v2rayNG. Never send port 53/853 or the
        // public resolver IPs `direct`: on a filtered network every lookup
        // then fails ("unknown host") while apps that connect to hardcoded
        // IPs keep working.
        //  1. Raw DNS from apps (UDP/TCP 53 on the tun inbound) is handed to
        //     the core's DNS module through a `dns` outbound.
        //  2. The DNS module's own upstream queries go out through the primary proxy outbound.
        boolean hasPortHijack = false;
        boolean hasDnsModuleRule = false;
        for (int i = 0; i < rules.length(); i++) {
            JSONObject rule = rules.optJSONObject(i);
            if (rule == null) {
                continue;
            }
            if (dnsOutboundTag.equals(rule.optString("outboundTag"))) {
                hasPortHijack = true;
            }
            if (ruleHasInboundTag(rule, dnsTag)) {
                hasDnsModuleRule = true;
            }
        }
        JSONArray newRules = buildMissingDnsRules(
                tunTag, dnsTag, dnsOutboundTag, primaryOutboundTag, hasPortHijack, hasDnsModuleRule);
        if (newRules.length() > 0) {
            for (int i = 0; i < rules.length(); i++) {
                newRules.put(rules.get(i));
            }
            routing.put("rules", newRules);
        }
    }

    private static boolean ruleHasInboundTag(JSONObject rule, String targetTag) {
        JSONArray inTags = rule.optJSONArray("inboundTag");
        if (inTags == null) {
            return false;
        }
        for (int j = 0; j < inTags.length(); j++) {
            if (targetTag.equals(inTags.optString(j))) {
                return true;
            }
        }
        return false;
    }

    private static JSONArray buildMissingDnsRules(
            String tunTag,
            String dnsTag,
            String dnsOutboundTag,
            String primaryOutboundTag,
            boolean hasPortHijack,
            boolean hasDnsModuleRule) throws JSONException {
        JSONArray newRules = new JSONArray();
        if (!hasPortHijack) {
            newRules.put(new JSONObject()
                    .put("type", "field")
                    .put("inboundTag", new JSONArray().put(tunTag))
                    .put("port", "53")
                    .put("outboundTag", dnsOutboundTag));
        }
        if (!hasDnsModuleRule) {
            newRules.put(new JSONObject()
                    .put("type", "field")
                    .put("inboundTag", new JSONArray().put(dnsTag))
                    .put("outboundTag", primaryOutboundTag));
        }
        return newRules;
    }
}
