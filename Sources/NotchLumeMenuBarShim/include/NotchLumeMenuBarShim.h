#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Ligação à MenuBarClientCore, framework privada do macOS 27 que limita a barra de menus a uma lista de apps.
// Nada fica gravado: o macOS repõe a barra quando a restrição é largada ou quando este processo termina.
// Adaptado do Hidden Bar (HBNativeVisibilityShim), © 2026 Console Labs, licença MIT (ver NOTICE).

/// A framework, as classes e os métodos usados existem neste macOS.
BOOL NLMenuBarIsAvailable(void);

/// Mostra só estes elementos do macOS e estas apps. `completion` corre na thread principal, com a restrição a guardar ou o erro.
void NLMenuBarActivate(NSArray<NSNumber *> *systemItems, NSArray<NSString *> *bundleIdentifiers,
                       void (^completion)(id _Nullable assertion, NSError *_Nullable error));

void NLMenuBarInvalidate(id assertion);

NS_ASSUME_NONNULL_END
