import Foundation

/// Plain-language names for the Jamf Pro notification types the Jamf Pro API reference lists
/// (`NotificationType`). English only, like the other text taken from Jamf: the card, the HTML
/// report and the workbook show the same words, and the workbook keeps the code beside them.
/// A type not listed here (Jamf adds some, and spells some its own way) reads as its code.
enum JamfNotificationTypeNames {
    static func plain(_ code: String) -> String? { names[code] }

    private static let names: [String: String] = [
        "APNS_CERT_REVOKED": "APNs certificate revoked",
        "APNS_CONNECTION_FAILURE": "APNs connection failure",
        "APPLE_SCHOOL_MANAGER_T_C_NOT_SIGNED": "Apple School Manager terms not signed",
        "BUILT_IN_CA_EXPIRED": "Built-in CA expired",
        "BUILT_IN_CA_EXPIRING": "Built-in CA expiring",
        "BUILT_IN_CA_RENEWAL_FAILED": "Built-in CA renewal failed",
        "BUILT_IN_CA_RENEWAL_SUCCESS": "Built-in CA renewed",
        "CLOUD_LDAP_CERT_EXPIRED": "Cloud LDAP certificate expired",
        "CLOUD_LDAP_CERT_WILL_EXPIRE": "Cloud LDAP certificate expiring",
        "DEP_INSTANCE_EXPIRED": "Automated Device Enrollment token expired",
        "DEP_INSTANCE_WILL_EXPIRE": "Automated Device Enrollment token expiring",
        "DEVICE_ENROLLMENT_PROGRAM_T_C_NOT_SIGNED": "Device enrollment terms not signed",
        "EXCEEDED_LICENSE_COUNT": "License count exceeded",
        "FREQUENT_INVENTORY_COLLECTION_POLICY": "Policy collects inventory too often",
        "GSX_CERT_EXPIRED": "GSX certificate expired",
        "GSX_CERT_WILL_EXPIRE": "GSX certificate expiring",
        "HCL_BIND_ERROR": "Healthcare Listener bind error",
        "HCL_ERROR": "Healthcare Listener error",
        "INSECURE_LDAP": "Insecure LDAP connection",
        "INVALID_REFERENCES_EXT_ATTR": "Invalid references in extension attributes",
        "INVALID_REFERENCES_POLICIES": "Invalid references in policies",
        "INVALID_REFERENCES_SCRIPTS": "Invalid references in scripts",
        "JAMF_CONNECT_UPDATE": "Jamf Connect update available",
        "JAMF_PROTECT_UPDATE": "Jamf Protect update available",
        "JIM_ERROR": "Jamf Infrastructure Manager error",
        "LDAP_CONNECTION_CHECK_THROUGH_JIM_FAILED": "LDAP check through Infrastructure Manager failed",
        "LDAP_CONNECTION_CHECK_THROUGH_JIM_SUCCESSFUL":
            "LDAP check through Infrastructure Manager succeeded",
        "MDM_EXTERNAL_SIGNING_CERTIFICATE_EXPIRED": "MDM signing certificate expired",
        "MDM_EXTERNAL_SIGNING_CERTIFICATE_EXPIRING": "MDM signing certificate expiring",
        "MDM_EXTERNAL_SIGNING_CERTIFICATE_EXPIRING_TODAY": "MDM signing certificate expires today",
        "MII_HEARTBEAT_FAILED_NOTIFICATION": "Inventory integration heartbeat failed",
        "MII_INVENTORY_UPLOAD_FAILED_NOTIFICATION": "Inventory integration upload failed",
        "MII_UNATHORIZED_RESPONSE_NOTIFICATION": "Inventory integration unauthorized",
        "PATCH_EXTENTION_ATTRIBUTE": "Patch extension attribute problem",
        "PATCH_UPDATE": "Patch definitions updated",
        "POLICY_MANAGEMENT_ACCOUNT_PAYLOAD_SECURITY_MULTIPLE":
            "Policies with a management account payload (several)",
        "POLICY_MANAGEMENT_ACCOUNT_PAYLOAD_SECURITY_SINGLE":
            "Policy with a management account payload",
        "PUSH_CERT_EXPIRED": "Push certificate expired",
        "PUSH_CERT_WILL_EXPIRE": "Push certificate expiring",
        "PUSH_PROXY_CERT_EXPIRED": "Push proxy certificate expired",
        "SSO_CERT_EXPIRED": "SSO certificate expired",
        "SSO_IDP_CERT_EXPIRED": "SSO identity provider certificate expired",
        "SSO_CERT_WILL_EXPIRE": "SSO certificate expiring",
        "SSO_IDP_CERT_WILL_EXPIRE": "SSO identity provider certificate expiring",
        "TOMCAT_SSL_CERT_EXPIRED": "Web server certificate expired",
        "TOMCAT_SSL_CERT_WILL_EXPIRE": "Web server certificate expiring",
        "USER_INITIATED_ENROLLMENT_MANAGEMENT_ACCOUNT_SECURITY_ISSUE":
            "User-initiated enrollment management account issue",
        "USER_MAID_DUPLICATE_ERROR": "Duplicate Managed Apple ID",
        "USER_MAID_MISMATCH_ERROR": "Managed Apple ID mismatch",
        "USER_MAID_ROSTER_DUPLICATE_ERROR": "Duplicate Managed Apple ID in roster",
        "VPP_ACCOUNT_EXPIRED": "Volume purchasing token expired",
        "VPP_ACCOUNT_WILL_EXPIRE": "Volume purchasing token expiring",
        "VPP_TOKEN_REVOKED": "Volume purchasing token revoked",
        "DEVICE_COMPLIANCE_CONNECTION_ERROR": "Device compliance connection error",
        "CONDITIONAL_ACCESS_CONNECTION_ERROR": "Conditional access connection error",
        "AZURE_AD_MIGRATION_REPORT_GENERATED": "Azure AD migration report ready",
        "BEYOND_CORP_CONNECTION_ERROR": "BeyondCorp connection error",
        "APP_INSTALLERS_NEW_APP_VERSION_AVAILABLE": "App Installers: new app version available",
        "APP_INSTALLERS_NEW_APP_VERSION_DEPLOYMENT_STARTED":
            "App Installers: new version deployment started",
        "APP_INSTALLERS_APP_VERSION_REMOVED": "App Installers: app version removed",
        "APP_INSTALLERS_APP_TITLE_REMOVED": "App Installers: app title removed",
        "APP_INSTALLERS_DEPLOYMENT_INSTALLATION_FAILED": "App Installers: installation failed",
        "SAML_RESPONSE_ASSERTION_SIGNING_REQUIRED": "SAML response assertion signing required",
        "DIRECTORY_CACHE_AWAITING_SYNC": "Directory cache awaiting sync",
        "PSSO_EXTERNAL_URL_UNAVAILABLE": "Platform SSO external URL unavailable",
    ]
}
