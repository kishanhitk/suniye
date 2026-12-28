id todo = (id)[NSMutableArray array];
id out = (id)[NSMutableString string];
id windows = (id)[(id)[NSApplication sharedApplication] windows];
unsigned long count = 0;
for (unsigned long i = 0; i < (unsigned long)[windows count]; i++) {
  id window = (id)[windows objectAtIndex:i];
  id view = (id)[(id)[window contentView] superview];
  id layer = view ? (id)[view layer] : (id)0;
  (void)[out appendString:((bool)[window isVisible] ? @"visible window " : @"hidden window ")];
  (void)[out appendString:(id)[window description]];
  (void)[out appendString:(layer ? @" with a layer\n" : @" with no layer\n")];
  if (layer) { (void)[todo addObject:layer]; }
}
id names = (id)[(id)[NSString stringWithUTF8String:"keyPath duration repeatCount repeatDuration autoreverses beginTime speed fromValue toValue byValue values keyTimes removedOnCompletion fillMode animations"] componentsSeparatedByString:@" "];
while ((unsigned long)[todo count] > 0) {
  id layer = (id)[todo lastObject];
  (void)[todo removeLastObject];
  count++;
  id keys = (id)[layer animationKeys];
  if (keys && (unsigned long)[keys count] > 0) {
    (void)[out appendString:@"\nLAYER "]; (void)[out appendString:(id)[layer description]];
    (void)[out appendString:@"\n  bounds "]; (void)[out appendString:(id)[(id)[layer valueForKey:@"bounds"] description]];
    (void)[out appendString:@" opacity "]; (void)[out appendString:(id)[(id)[layer valueForKey:@"opacity"] description]];
    (void)[out appendString:@" hidden "]; (void)[out appendString:(id)[(id)[layer valueForKey:@"hidden"] description]];
    id parent = layer;
    while (parent) {
      id owner = (id)[parent delegate];
      if (owner) { (void)[out appendString:@"\n  in "]; (void)[out appendString:(id)[owner description]]; }
      parent = (id)[parent superlayer];
    }
    for (unsigned long k = 0; k < (unsigned long)[keys count]; k++) {
      id key = (id)[keys objectAtIndex:k];
      id animation = (id)[layer animationForKey:key];
      (void)[out appendString:@"\n  ANIMATION "]; (void)[out appendString:key]; (void)[out appendString:@": "]; (void)[out appendString:(id)[animation description]];
      for (unsigned long n = 0; n < (unsigned long)[names count]; n++) {
        id name = (id)[names objectAtIndex:n];
        id value = (id)[animation valueForKey:name];
        if (value) { (void)[out appendString:@"\n    "]; (void)[out appendString:name]; (void)[out appendString:@" "]; (void)[out appendString:(id)[value description]]; }
      }
    }
  }
  id mask = (id)[layer mask];
  if (mask) { (void)[todo addObject:mask]; }
  id kids = (id)[layer sublayers];
  if (kids) { (void)[todo addObjectsFromArray:kids]; }
}
(void)[out appendString:@"\nlayers in all: "]; (void)[out appendString:(id)[(id)[NSNumber numberWithUnsignedLong:count] description]];
(id)out
