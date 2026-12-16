//
//  MoonbumBitrate.h
//  Moonbum (Tors utgave av VoidLink)
//
//  Variabel bitrate: senker bitraten mens strømmen går når nettet blir dårlig,
//  og øker den igjen når nettet er bra. Krever en PC som kan endre bitrate
//  underveis (Vibepollo 1.18 eller nyere: GET /api/abr/capabilities og
//  GET /bitrate?bitrate=<kbps> over den parede HTTPS-forbindelsen).
//  Mot vanlig Sunshine gjør den ingenting – strømmen går som før.
//

#import <Foundation/Foundation.h>

@class StreamConfiguration;
@class Connection;

@interface MoonbumBitrate : NSObject

- (instancetype)initWithConfig:(StreamConfiguration *)config connection:(Connection *)connection;
- (void)start;
- (void)stop;

@end
