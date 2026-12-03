function I = simpson(f, a, b, n)
%SIMPSON Composite Simpson's rule for the integral of f over [a, b].
%   I = SIMPSON(f, a, b, n) uses n equal subintervals; n must be even.
    if mod(n, 2) ~= 0
        error('simpson:n', 'n must be even');
    end
    x = linspace(a, b, n + 1);
    y = f(x);
    h = (b - a) / n;
    I = h / 3 * (y(1) + 4 * sum(y(2:2:end-1)) + 2 * sum(y(3:2:end-2)) + y(end));
end
