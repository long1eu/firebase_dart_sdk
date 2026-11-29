class Exposed {
  const Exposed();
}

class InternalHelper {}

InternalHelper makeHelper() => InternalHelper();

class NotExported {
  NotExported.internal();
}
