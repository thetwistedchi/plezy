/// Fork: whole calendar days from [from] to [to] (negative when [to] is
/// earlier), by their dates as they stand.
///
/// Counted in UTC: across a daylight saving change two local midnights are 23
/// or 25 hours apart, which `difference().inDays` turns into a day too few.
int calendarDaysBetween(DateTime from, DateTime to) =>
    DateTime.utc(to.year, to.month, to.day).difference(DateTime.utc(from.year, from.month, from.day)).inDays;
