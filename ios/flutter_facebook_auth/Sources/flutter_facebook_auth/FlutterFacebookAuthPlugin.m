// Objective-C on purpose. Meta builds the 19.1.0 XCFrameworks with Swift 6.4, and older Xcode
// versions cannot parse their .swiftinterface files ("Swift::String"). Objective-C reads only the
// headers, so the plugin builds with either Xcode. Do not import the Facebook SDK from Swift here.

#import "include/flutter_facebook_auth/FlutterFacebookAuthPlugin.h"

#import <FBSDKCoreKit/FBSDKCoreKit.h>
#import <FBSDKCoreKit/FBSDKCoreKit-Swift.h>
#import <FBSDKLoginKit/FBSDKLoginKit.h>
#import <FBSDKLoginKit/FBSDKLoginKit-Swift.h>

static NSString *const kLimitedLoginKey = @"facebook_limited_login";

/// Channel arguments and results carry a missing value as NSNull.
static id OrNull(id _Nullable value) {
  return value ?: [NSNull null];
}

static NSString *_Nullable StringOrNil(id _Nullable value) {
  return [value isKindOfClass:[NSString class]] ? value : nil;
}

@interface FlutterFacebookAuthPlugin ()
@property (nonatomic, strong) FBSDKLoginManager *loginManager;
@property (nonatomic, copy, nullable) FlutterResult pendingResult;
@end

@implementation FlutterFacebookAuthPlugin

+ (void)registerWithRegistrar:(NSObject<FlutterPluginRegistrar> *)registrar {
  FlutterMethodChannel *channel =
      [FlutterMethodChannel methodChannelWithName:@"app.meedu/flutter_facebook_auth"
                                  binaryMessenger:[registrar messenger]];
  FlutterFacebookAuthPlugin *instance = [[FlutterFacebookAuthPlugin alloc] init];
  [registrar addMethodCallDelegate:instance channel:channel];
  [registrar addApplicationDelegate:instance];
  [registrar addSceneDelegate:instance];
}

- (instancetype)init {
  self = [super init];
  if (self) {
    _loginManager = [[FBSDKLoginManager alloc] init];
  }
  return self;
}

#pragma mark - Method channel

- (void)handleMethodCall:(FlutterMethodCall *)call result:(FlutterResult)result {
  NSDictionary *args = [call.arguments isKindOfClass:[NSDictionary class]] ? call.arguments : @{};

  if ([call.method isEqualToString:@"login"]) {
    BOOL limited = [StringOrNil(args[@"tracking"]) isEqualToString:@"limited"];
    [self loginWithPermissions:args[@"permissions"]
                      tracking:limited ? FBSDKLoginTrackingLimited : FBSDKLoginTrackingEnabled
                         nonce:StringOrNil(args[@"nonce"])
                        result:result];
  } else if ([call.method isEqualToString:@"getAccessToken"]) {
    FBSDKAccessToken *token = FBSDKAccessToken.currentAccessToken;
    FBSDKAuthenticationToken *authToken = FBSDKAuthenticationToken.currentAuthenticationToken;
    if (token != nil && !token.isExpired) {
      result([self dataForAccessToken:token
                  authenticationToken:authToken
                       isLimitedLogin:[self isLimitedLogin]]);
    } else if (authToken != nil) {
      result([self dataForAccessToken:nil
                  authenticationToken:authToken
                       isLimitedLogin:[self isLimitedLogin]]);
    } else {
      result(nil);
    }
  } else if ([call.method isEqualToString:@"getUserData"]) {
    [self getUserDataWithFields:args[@"fields"] result:result];
  } else if ([call.method isEqualToString:@"logOut"]) {
    [self.loginManager logOut];
    result(nil);
  } else if ([call.method isEqualToString:@"updateAutoLogAppEventsEnabled"]) {
    FBSDKSettings.sharedSettings.isAutoLogAppEventsEnabled = [args[@"enabled"] boolValue];
    result(nil);
  } else if ([call.method isEqualToString:@"isAutoLogAppEventsEnabled"]) {
    result(@(FBSDKSettings.sharedSettings.isAutoLogAppEventsEnabled));
  } else {
    result(FlutterMethodNotImplemented);
  }
}

- (void)loginWithPermissions:(NSArray<NSString *> *)permissions
                    tracking:(FBSDKLoginTracking)tracking
                       nonce:(nullable NSString *)nonce
                      result:(FlutterResult)result {
  if (self.pendingResult != nil) {
    self.pendingResult([FlutterError
        errorWithCode:@"OPERATION_IN_PROGRESS"
              message:@"The method login called while another Facebook login operation was in progress."
              details:nil]);
    return;
  }
  self.pendingResult = result;

  // Without tracking permission Facebook only gives a limited login.
  BOOL isLimitedLogin = [[FBSDKDomainHandler sharedInstance] isDomainHandlingEnabled]
      && !FBSDKSettings.sharedSettings.isAdvertiserTrackingEnabled;

  FBSDKLoginConfiguration *configuration = [[FBSDKLoginConfiguration alloc]
      initWithPermissions:permissions
                 tracking:isLimitedLogin ? FBSDKLoginTrackingLimited : tracking
                    nonce:nonce ?: [NSUUID UUID].UUIDString
                appSwitch:FBSDKAppSwitchEnabled];
  if (configuration == nil) {
    [self finishWithErrorCode:@"FAILED" message:@"Invalid Facebook login configuration"];
    return;
  }

  __weak typeof(self) weakSelf = self;
  [self.loginManager
      logInFromViewController:[self mainWindow].rootViewController
                configuration:configuration
                   completion:^(FBSDKLoginManagerLoginResult *_Nullable loginResult,
                                NSError *_Nullable error) {
    __strong typeof(weakSelf) strongSelf = weakSelf;
    if (strongSelf == nil) {
      return;
    }
    if (loginResult == nil || error != nil) {
      [strongSelf finishWithErrorCode:@"FAILED"
                              message:error.localizedDescription ?: @"Unknown Facebook login error"];
    } else if (loginResult.isCancelled) {
      [strongSelf finishWithErrorCode:@"CANCELLED"
                              message:@"User has cancelled login with facebook"];
    } else {
      [[NSUserDefaults standardUserDefaults] setBool:isLimitedLogin forKey:kLimitedLoginKey];
      [strongSelf finishWithData:
          [strongSelf dataForAccessToken:loginResult.token
                     authenticationToken:FBSDKAuthenticationToken.currentAuthenticationToken
                          isLimitedLogin:isLimitedLogin]];
    }
  }];
}

- (void)getUserDataWithFields:(NSString *)fields result:(FlutterResult)result {
  FBSDKGraphRequest *request = [[FBSDKGraphRequest alloc] initWithGraphPath:@"me"
                                                                 parameters:@{@"fields" : fields}];
  [request startWithCompletion:^(id<FBSDKGraphRequestConnecting> _Nullable connection,
                                 id _Nullable response,
                                 NSError *_Nullable error) {
    if (error != nil) {
      result([FlutterError errorWithCode:@"FAILED" message:error.localizedDescription details:nil]);
    } else {
      result(response);
    }
  }];
}

- (NSDictionary<NSString *, id> *)dataForAccessToken:(nullable FBSDKAccessToken *)token
                                 authenticationToken:(nullable FBSDKAuthenticationToken *)authToken
                                      isLimitedLogin:(BOOL)isLimitedLogin {
  if (isLimitedLogin || token == nil) {
    FBSDKProfile *profile = FBSDKProfile.currentProfile;
    return @{
      @"type" : @"limited",
      @"userId" : OrNull(profile.userID),
      @"userEmail" : OrNull(profile.email),
      @"userName" : OrNull(profile.name),
      @"token" : OrNull(authToken.tokenString),
      @"nonce" : OrNull(authToken.nonce),
    };
  }
  return @{
    @"type" : @"classic",
    @"token" : token.tokenString,
    @"userId" : token.userID,
    @"expires" : @(llround(token.expirationDate.timeIntervalSince1970 * 1000)),
    @"applicationId" : token.appID,
    @"grantedPermissions" : token.permissions.allObjects,
    @"declinedPermissions" : token.declinedPermissions.allObjects,
    @"authenticationToken" : OrNull(authToken.tokenString),
  };
}

- (void)finishWithData:(id)data {
  FlutterResult result = self.pendingResult;
  self.pendingResult = nil;
  if (result != nil) {
    result(data);
  }
}

- (void)finishWithErrorCode:(NSString *)code message:(NSString *)message {
  [self finishWithData:[FlutterError errorWithCode:code message:message details:nil]];
}

- (BOOL)isLimitedLogin {
  return [[NSUserDefaults standardUserDefaults] boolForKey:kLimitedLoginKey];
}

- (nullable UIWindow *)mainWindow {
  id<UIApplicationDelegate> appDelegate = UIApplication.sharedApplication.delegate;
  if ([appDelegate respondsToSelector:@selector(window)] && appDelegate.window != nil) {
    return appDelegate.window;
  }
  for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
    if (![scene.session.role isEqualToString:UIWindowSceneSessionRoleApplication]) {
      continue;
    }
    id delegate = scene.delegate;
    if ([delegate conformsToProtocol:@protocol(UIWindowSceneDelegate)]
        && [delegate respondsToSelector:@selector(window)]) {
      return ((id<UIWindowSceneDelegate>)delegate).window;
    }
    return nil;
  }
  return nil;
}

#pragma mark - App and scene callbacks (return from the Facebook app)

- (BOOL)application:(UIApplication *)application
    didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
  [FBSDKApplicationDelegate.sharedInstance application:application
                         didFinishLaunchingWithOptions:launchOptions];
  // SDK 19 sends screen titles, links and screen layout by default, separately from
  // automatic event logging. Collection starts after the first frame, so this stops it in time.
  FBSDKSettings.sharedSettings.isMetaDataCollectionEnabled = NO;
  FBSDKSettings.sharedSettings.isAutoLogProductImprovementEnabled = NO;
  return YES;
}

- (BOOL)application:(UIApplication *)application
            openURL:(NSURL *)url
            options:(NSDictionary<UIApplicationOpenURLOptionsKey, id> *)options {
  return [FBSDKApplicationDelegate.sharedInstance
        application:application
            openURL:url
  sourceApplication:options[UIApplicationOpenURLOptionsSourceApplicationKey]
         annotation:options[UIApplicationOpenURLOptionsAnnotationKey]];
}

/// With UIScene, iOS delivers the fb<APP_ID>:// callback here instead of application:openURL:options:.
- (BOOL)scene:(UIScene *)scene openURLContexts:(NSSet<UIOpenURLContext *> *)URLContexts {
  for (UIOpenURLContext *context in URLContexts) {
    if (![context.URL.scheme hasPrefix:@"fb"]) {
      continue;
    }
    if ([FBSDKApplicationDelegate.sharedInstance application:UIApplication.sharedApplication
                                                     openURL:context.URL
                                           sourceApplication:context.options.sourceApplication
                                                  annotation:context.options.annotation]) {
      return YES;
    }
  }
  return NO;
}

@end
