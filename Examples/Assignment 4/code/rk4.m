function [t,w] = rk4(f, a, b, alpha, N)
%RK4 Classical fourth-order Runge-Kutta for a scalar initial-value problem.
validateattributes(N, {'numeric'}, {'scalar','integer','positive','finite'});
h = (b-a)/N;
t = linspace(a,b,N+1).';
w = nan(N+1,1);
w(1) = alpha;
for i = 1:N
    k1 = f(t(i),w(i));
    k2 = f(t(i)+h/2,w(i)+h*k1/2);
    k3 = f(t(i)+h/2,w(i)+h*k2/2);
    k4 = f(t(i)+h,w(i)+h*k3);
    next = w(i)+h*(k1+2*k2+2*k3+k4)/6;
    if ~isfinite(next)
        warning('rk4:NonfiniteSolution', ...
            'Nonfinite RK4 value at step %d; remaining values are NaN.',i);
        break
    end
    w(i+1) = next;
end
end
