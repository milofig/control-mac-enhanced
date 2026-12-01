#import <Foundation/Foundation.h>
#import <crt_externs.h>
extern "C" void *SteamAPI_SteamUser_v023();
extern "C" uint64_t SteamAPI_ISteamUser_GetSteamID(void *);
extern "C" void controlInstallAbilities(const uint8_t *);
void controlSetFlightOwner(NSString *);
void controlLoadAbilityPreferences(NSString *);
NSDictionary *controlLiveAbilities();
bool controlSteamLoansAvailable();
NSDictionary *controlFlightSettings();
NSDictionary *controlRestrictedAreaState();
bool controlRequestAbility(NSString *,NSString *,bool);
// Called on the settings bridge's serial service thread.
static NSString *profile;
#ifdef CONTROL_STORE_BUILD
void storeReloadLoanPreferences(bool);
bool storeRequestLoan(NSString *,bool);
bool storeLoansAvailable();
NSDictionary *storeLiveLoans();
#endif
bool macCheatsEnabled(){return profile && [NSUserDefaults.standardUserDefaults boolForKey:[@"ControlCheatsEnabled." stringByAppendingString:profile]];}
void controlSuspendAbilities();
void controlGateFlight(bool);
bool setMacCheatsEnabled(bool enabled){
 if (!profile) return false;
 [NSUserDefaults.standardUserDefaults setBool:enabled forKey:[@"ControlCheatsEnabled." stringByAppendingString:profile]];
#ifdef CONTROL_STORE_BUILD
 if (![NSUserDefaults.standardUserDefaults synchronize]) return false;
#endif
#ifdef CONTROL_STORE_BUILD
 storeReloadLoanPreferences(enabled);
#else
 if(enabled) controlLoadAbilityPreferences(profile); else controlSuspendAbilities();
#endif
 controlGateFlight(enabled); return true;
}
bool initializeMacCheats(){
 if(profile)return true;
 #ifdef CONTROL_STORE_BUILD
 // Preferences belong to this Mac user's App Store game container.
 if([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.remedygames.control-ue"]){
     profile=@"app-store";
     controlSetFlightOwner(profile);
     controlGateFlight(macCheatsEnabled());
     storeReloadLoanPreferences(macCheatsEnabled());
     return true;
 }
#endif
 auto user=SteamAPI_SteamUser_v023(); if(!user)return false;
 auto id=SteamAPI_ISteamUser_GetSteamID(user);if(!id)return false;
 profile=[NSString stringWithFormat:@"%032llx",(unsigned long long)id];
 controlSetFlightOwner(profile);
 controlGateFlight(macCheatsEnabled());
 if(macCheatsEnabled()) controlLoadAbilityPreferences(profile);
 controlInstallAbilities(reinterpret_cast<const uint8_t*>(_NSGetMachExecuteHeader()));
 return true;
}
bool controlSetAbilityPreference(NSString *key,bool enabled){
#ifdef CONTROL_STORE_BUILD
 return profile && storeRequestLoan(key,enabled);
#else
 return profile && controlRequestAbility(profile,key,enabled);
#endif
}
#ifdef CONTROL_STORE_BUILD
NSDictionary *storeInventoryCounts();
#endif
NSString *controlCheatStateJSON(){
 NSMutableDictionary *state=[controlLiveAbilities() mutableCopy];
#ifdef CONTROL_STORE_BUILD
 NSDictionary *inventory=storeInventoryCounts();
 state[@"inventory"]=inventory;
 [state addEntriesFromDictionary:storeLiveLoans()];
 state[@"borrowingAvailable"]=@(storeLoansAvailable());
#else
 state[@"borrowingAvailable"]=@(controlSteamLoansAvailable());
#endif
 state[@"enabled"]=@(macCheatsEnabled());state[@"available"]=@(profile!=nil);
 if(!profile && [NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.remedygames.control-ue"])
     state[@"unavailableReason"]=@"Borrowed powers and weapons are unavailable in this App Store preview.";
 state[@"flight"]=controlFlightSettings();state[@"restricted_areas"]=controlRestrictedAreaState();
 NSData *data=[NSJSONSerialization dataWithJSONObject:state options:0 error:nil];
 return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"{}";
}
