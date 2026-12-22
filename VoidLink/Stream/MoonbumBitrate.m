//
//  MoonbumBitrate.m
//  Moonbum (Tors utgave av VoidLink)
//
//  Se MoonbumBitrate.h. Hele logikken ligger her, så oppdateringer fra
//  VoidLink gir få konflikter. Kroken er to linjer i StreamManager.m.
//

#import "MoonbumBitrate.h"
#import "Connection.h"
#import "HttpManager.h"
#import "HttpRequest.h"
#import "HttpResponse.h"
#import "StreamConfiguration.h"
#import "Utils.h"

#import <QuartzCore/QuartzCore.h>
#include <Limelight.h>
#include <stdatomic.h>
#include <errno.h>

// Regulator-innstillinger (bevisst forsiktige: heller litt for lav enn hakking).
static const double kTickSeconds          = 1.0;   // én måling per sekund (VoidLink lager 1 s statistikkvinduer)
static const double kStartDelaySeconds    = 5.0;   // la strømmen komme i gang før vi spør PC-en
static const double kBadLoss              = 0.05;  // ≥5 % tapte bilder i ett sekund = dårlig
static const double kSevereLoss           = 0.20;  // ≥20 % = kraftig fall, senk med en gang
static const double kGoodLoss             = 0.01;  // <1 % = bra
static const int    kBadSecondsToLower    = 2;     // to dårlige sekunder på rad før vi senker
static const double kLowerFactor          = 0.70;  // senk til 70 %
static const double kSevereLowerFactor    = 0.50;  // ved kraftig fall: senk til 50 %
static const double kMinSecondsBetweenCuts = 3.0;
static const int    kGoodSecondsToRaise   = 15;    // 15 gode sekunder før vi prøver høyere
static const double kRaiseFactor          = 1.20;  // øk med 20 % om gangen
static const double kMaxRaiseWaitSeconds  = 60.0;  // feilet en økning, vent lenger neste gang (inntil 60 s)
static const int    kFloorKbps            = 500;   // aldri lavere enn 0,5 Mbit/s (på ledningen) – Tor 16.12: må under 2 Mbit/s

static const double kRetrySeconds         = 3.0;   // PC-en svarte ikke på en endring: send den på nytt etter så lenge
static const double kCapsRetrySeconds     = 10.0;  // PC-en svarte ikke på om den kan endre bitrate: spør igjen
static const double kPendingPoorMaxAge    = 15.0;  // «dårlig forbindelse» eldre enn dette kutter ikke lenger av seg selv
static const int    kFloorTicksForNewRtt  = 30;    // høy ping uten tap så lenge på gulvet: pingen er bare slik nå

NSString *const MoonbumPoorConnectionNotification = @"MoonbumPoorConnectionNotification";
NSString *const MoonbumBitrateChangedNotification = @"MoonbumBitrateChangedNotification";

// PC-en svarte ikke (tidsavbrudd, brudd, nett borte) – ikke det samme som at den sa nei.
static BOOL MoonbumNoAnswer(HttpResponse *resp) {
    return resp.statusCode < 0 || resp.statusCode == EHOSTDOWN;
}

@implementation MoonbumBitrate {
    StreamConfiguration *_config;
    __weak Connection *_connection;
    HttpManager *_hMan;
    dispatch_queue_t _queue;
    dispatch_source_t _timer;
    atomic_bool _stopped;

    BOOL _supported;
    BOOL _capsChecked;     // har spurt PC-en om den kan endre bitrate
    BOOL _denied;          // PC-en sa nei (mangler «View stream» i Vibepollo)
    BOOL _pendingPoor;     // dårlig forbindelse kom før PC-en hadde svart
    CFTimeInterval _pendingPoorTime;
    int _unconfirmedKbps;  // sendt, men uten svar: vi vet ikke om PC-en byttet (0 = ingen)
    BOOL _unconfirmedPoor;
    int _floorRttTicks;
    id _poorObserver;
    int _ceilingKbps;      // bitraten Tor har valgt i innstillingene (taket)
    int _currentKbps;      // bitraten vi sist ba om (på ledningen)
    CFTimeInterval _lastStatsEnd;
    CFTimeInterval _lastChange;
    CFTimeInterval _lastRaise;
    double _raiseWait;
    int _badStreak;
    int _goodStreak;
    uint32_t _baselineRtt;
}

- (instancetype)initWithConfig:(StreamConfiguration *)config connection:(Connection *)connection {
    self = [super init];
    if (self) {
        _config = config;
        _connection = connection;
        _queue = dispatch_queue_create("no.sparhell.moonbum.bitrate", DISPATCH_QUEUE_SERIAL);
        atomic_init(&_stopped, false);
        _ceilingKbps = config.bitRate;
        _currentKbps = config.bitRate;
        _raiseWait = kGoodSecondsToRaise;
        _baselineRtt = UINT32_MAX;
    }
    return self;
}

- (void)start {
    // Tor (17.12.2026): bryteren «Senk ved dårlig nett» på startskjermen (MoonbumHome, på som standard).
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if ([defaults objectForKey:@"MoonbumSenkBitrate"] != nil && ![defaults boolForKey:@"MoonbumSenkBitrate"]) {
        return;
    }
    if (_ceilingKbps <= kFloorKbps) {
        return; // allerede så lavt at det ikke er noe å senke
    }
    __weak MoonbumBitrate *weakObs = self;
    _poorObserver = [[NSNotificationCenter defaultCenter] addObserverForName:MoonbumPoorConnectionNotification
                                                                      object:nil
                                                                       queue:nil
                                                                  usingBlock:^(NSNotification *note) {
        MoonbumBitrate *strong = weakObs;
        if (!strong || [strong isStopped]) return;
        dispatch_async(strong->_queue, ^{
            [strong poorConnection];
        });
    }];
    _hMan = [[HttpManager alloc] initWithAddress:_config.host httpsPort:_config.httpsPort serverCert:_config.serverCert];
    if (_config.usesUSBStreamTunnel || _config.easyTierEndpoint.length) {
        _hMan.requiresPinnedServer = YES;
    }
    __weak MoonbumBitrate *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kStartDelaySeconds * NSEC_PER_SEC)), _queue, ^{
        [weakSelf checkCapabilitiesAndRun];
    });
}

- (void)stop {
    atomic_store(&_stopped, true);
    if (_poorObserver) {
        [[NSNotificationCenter defaultCenter] removeObserver:_poorObserver];
        _poorObserver = nil;
    }
    [_hMan cancelRequests];
    dispatch_async(_queue, ^{
        if (self->_timer) {
            dispatch_source_cancel(self->_timer);
            self->_timer = nil;
        }
    });
}

- (BOOL)isStopped {
    return atomic_load(&_stopped);
}

#pragma mark - PC-støtte

- (void)checkCapabilitiesAndRun {
    if ([self isStopped]) return;

    NSURLRequest *req = [_hMan newHttpsRequestForPath:@"/api/abr/capabilities" queryItems:@[] timeout:5];
    HttpResponse *resp = [[HttpResponse alloc] init];
    [_hMan executeRequestSynchronously:[HttpRequest requestForResponse:resp withUrlRequest:req]
                              deadline:dispatch_time(DISPATCH_TIME_NOW, 6 * NSEC_PER_SEC)];
    if ([self isStopped]) return;

    // Uten svar vet vi ingenting (typisk når nettet er dårlig fra start). Før ble det tolket som
    // «kan ikke endre bitrate», og bitraten sto fast resten av økten. Spør igjen i stedet.
    if (MoonbumNoAnswer(resp)) {
        Log(LOG_W, @"Moonbum bitrate: PC-en svarte ikke (%ld) – spør igjen", (long)resp.statusCode);
        __weak MoonbumBitrate *weakRetry = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kCapsRetrySeconds * NSEC_PER_SEC)), _queue, ^{
            [weakRetry checkCapabilitiesAndRun];
        });
        return;
    }

    BOOL supported = NO;
    if (resp.data.length > 0) {
        id json = [NSJSONSerialization JSONObjectWithData:resp.data options:0 error:nil];
        if ([json isKindOfClass:[NSDictionary class]]) {
            id features = json[@"features"];
            if ([features isKindOfClass:[NSArray class]] && [features containsObject:@"runtime_bitrate"]) {
                supported = YES;
            }
        }
    }

    _capsChecked = YES;
    if (!supported) {
        if (_pendingPoor) {
            _pendingPoor = NO;
            [self postKbps:_currentKbps status:@"unsupported" poor:YES];
        }
        Log(LOG_I, @"Moonbum bitrate: PC-en kan ikke endre bitrate underveis (vanlig Sunshine?) – fast bitrate %d kbps", _ceilingKbps);
        return;
    }

    Log(LOG_I, @"Moonbum bitrate: variabel bitrate på, tak %d kbps", _ceilingKbps);
    _supported = YES;
    _lastChange = CACurrentMediaTime();
    _lastRaise = 0;

    _timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
    dispatch_source_set_timer(_timer, dispatch_time(DISPATCH_TIME_NOW, 0), (uint64_t)(kTickSeconds * NSEC_PER_SEC), (uint64_t)(0.1 * NSEC_PER_SEC));
    __weak MoonbumBitrate *weakSelf = self;
    dispatch_source_set_event_handler(_timer, ^{
        [weakSelf tick];
    });
    dispatch_resume(_timer);

    if (_pendingPoor) {
        _pendingPoor = NO;
        if (CACurrentMediaTime() - _pendingPoorTime <= kPendingPoorMaxAge) [self poorConnection];
    }
}

#pragma mark - Dårlig forbindelse: rett ned til gulvet

// Kalles på _queue. Tor 17.12.2026: ved «Poor connection to PC» skal den bare
// kutte til 0,5 Mbit/s og vise det – ikke trappe ned 70 % om gangen.
- (void)poorConnection {
    if ([self isStopped]) return;
    if (!_capsChecked) {
        _pendingPoor = YES; // PC-en har ikke svart ennå – gjør det når den har
        _pendingPoorTime = CACurrentMediaTime();
        return;
    }
    if (!_supported) {
        [self postKbps:_currentKbps status:(_denied ? @"denied" : @"unsupported") poor:YES];
        return;
    }
    if (_currentKbps <= kFloorKbps && _unconfirmedKbps == 0) {
        [self postKbps:_currentKbps status:@"ok" poor:YES]; // allerede nede – vis det likevel
        return;
    }
    CFTimeInterval now = CACurrentMediaTime();
    if (_lastRaise > 0 && now - _lastRaise < 10) {
        _raiseWait = MIN(_raiseWait * 2, kMaxRaiseWaitSeconds);
    }
    Log(LOG_I, @"Moonbum bitrate: dårlig forbindelse – kutter %d → %d kbps", _currentKbps, kFloorKbps);
    [self applyKbps:kFloorKbps now:now poor:YES retry:NO];
    _badStreak = 0;
    _goodStreak = 0;
}

- (void)postKbps:(int)kbps status:(NSString *)status poor:(BOOL)poor {
    NSDictionary *info = @{@"kbps": @(kbps), @"status": status, @"poor": @(poor)};
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:MoonbumBitrateChangedNotification object:nil userInfo:info];
    });
}

#pragma mark - Regulatoren

- (void)tick {
    if ([self isStopped] || !_supported) return;
    // Forrige endring fikk ikke svar. Da kan PC-en stå på en annen bitrate enn vi tror: ble et kutt
    // utført uten at svaret kom fram, sto bildet på 0,5 Mbit/s resten av økten, fordi vi trodde vi lå på taket.
    if (_unconfirmedKbps > 0) {
        CFTimeInterval retryNow = CACurrentMediaTime();
        if (retryNow - _lastChange >= kRetrySeconds) {
            [self applyKbps:_unconfirmedKbps now:retryNow poor:_unconfirmedPoor retry:YES];
        }
        return;
    }

    Connection *connection = _connection;
    if (!connection) return;

    video_stats_t stats;
    if (![connection getVideoStats:&stats]) return;
    if (stats.endTime == _lastStatsEnd || stats.totalFrames <= 0) return; // samme vindu som sist
    _lastStatsEnd = stats.endTime;

    double loss = (double)stats.networkDroppedFrames / (double)stats.totalFrames;

    BOOL rttBad = NO;
    uint32_t rtt = 0, variance = 0;
    if (!atomic_load(&_stopped) && LiGetEstimatedRttInfo(&rtt, &variance) && rtt > 0) {
        if (rtt < _baselineRtt) _baselineRtt = rtt;
        // Køer som fylles viser seg som økende ping før bildene faller ut.
        uint32_t limit = MAX(_baselineRtt * 2, _baselineRtt + 60);
        rttBad = rtt > limit;
    }

    // Bytter telefonen nett (wifi → mobil) midt i strømmen, blir pingen høyere for godt. Da ble den gamle, lave
    // pingen brukt som fasit og bitraten holdt på gulvet. På gulvet er det ikke vi som fyller køen: godta ny ping.
    if (rttBad && loss < kGoodLoss && _currentKbps <= kFloorKbps) {
        if (++_floorRttTicks >= kFloorTicksForNewRtt) {
            Log(LOG_I, @"Moonbum bitrate: ny normal ping %u ms (var %u)", rtt, _baselineRtt);
            _baselineRtt = rtt;
            _floorRttTicks = 0;
        }
    } else {
        _floorRttTicks = 0;
    }

    BOOL severe = loss >= kSevereLoss;
    BOOL bad = loss >= kBadLoss || rttBad;
    BOOL good = loss < kGoodLoss && !rttBad;

    if (bad) { _badStreak++; _goodStreak = 0; }
    else if (good) { _goodStreak++; _badStreak = 0; }
    else { _badStreak = 0; _goodStreak = 0; }

    CFTimeInterval now = CACurrentMediaTime();

    // Senk
    if ((severe || _badStreak >= kBadSecondsToLower) && now - _lastChange >= kMinSecondsBetweenCuts && _currentKbps > kFloorKbps) {
        // Feilet en økning nettopp: vent lenger før neste forsøk oppover.
        if (_lastRaise > 0 && now - _lastRaise < 10) {
            _raiseWait = MIN(_raiseWait * 2, kMaxRaiseWaitSeconds);
        }
        int target = (int)(_currentKbps * (severe ? kSevereLowerFactor : kLowerFactor));
        target = MAX(target, kFloorKbps);
        Log(LOG_I, @"Moonbum bitrate: senker %d → %d kbps (tap %.0f %%, ping %u ms)", _currentKbps, target, loss * 100, rtt);
        [self applyKbps:target now:now poor:NO retry:NO];
        _badStreak = 0;
        return;
    }

    // Øk
    if (_goodStreak >= _raiseWait && now - _lastChange >= _raiseWait && _currentKbps < _ceilingKbps) {
        int target = MIN((int)(_currentKbps * kRaiseFactor), _ceilingKbps);
        Log(LOG_I, @"Moonbum bitrate: øker %d → %d kbps", _currentKbps, target);
        [self applyKbps:target now:now poor:NO retry:NO];
        _lastRaise = now;
        _goodStreak = 0;
        // Holder økningen i et halvt minutt, går ventetiden sakte ned igjen.
        _raiseWait = MAX(kGoodSecondsToRaise, _raiseWait * 0.75);
    }
}

- (void)applyKbps:(int)wireKbps now:(CFTimeInterval)now poor:(BOOL)poor retry:(BOOL)retry {
    // Vibepollo setter tallet rett på koderen. Trekk fra plass til lyd,
    // pakkehoder og feilretting, som PC-en gjør selv ved oppstart.
    // Ved lave bitrater er fast fradrag på 500 kbps for mye: bruk høyst en fjerdedel.
    int overhead = MIN(500, wireKbps / 4);
    int encoderKbps = MAX(250, (int)(wireKbps * 0.80) - overhead);

    NSURLRequest *req = [_hMan newHttpsRequestForPath:@"/bitrate"
                                           queryItems:@[[NSURLQueryItem queryItemWithName:@"bitrate" value:[NSString stringWithFormat:@"%d", encoderKbps]]]
                                              timeout:3];
    HttpResponse *resp = [[HttpResponse alloc] init];
    [_hMan executeRequestSynchronously:[HttpRequest requestForResponse:resp withUrlRequest:req]
                              deadline:dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC)];
    if ([self isStopped]) return;

    if (MoonbumNoAnswer(resp)) {
        // Vet ikke om PC-en fikk den. Send på nytt til den svarer – men aldri en økning på et nett som ikke svarer.
        _unconfirmedKbps = MIN(wireKbps, _currentKbps);
        _unconfirmedPoor = poor;
        _lastChange = CACurrentMediaTime();
        Log(LOG_W, @"Moonbum bitrate: fikk ikke svar på %d kbps (%ld)", wireKbps, (long)resp.statusCode);
        if (poor && !retry) [self postKbps:_currentKbps status:@"failed" poor:YES];
        return;
    }
    _unconfirmedKbps = 0;

    _lastChange = now;
    if (resp.statusCode == 200) {
        _currentKbps = wireKbps;
        [self postKbps:wireKbps status:@"ok" poor:poor];
        return;
    }
    Log(LOG_W, @"Moonbum bitrate: PC-en avviste %d kbps (%ld: %@)", encoderKbps, (long)resp.statusCode, resp.statusMessage);
    if (resp.statusCode == 403) {
        // Mangler tillatelsen «View stream» i Vibepollo – ikke mas videre denne økten.
        _supported = NO;
        _denied = YES;
        [self postKbps:_currentKbps status:@"denied" poor:poor];
    } else if (poor) {
        [self postKbps:_currentKbps status:@"failed" poor:YES];
    }
}

@end
